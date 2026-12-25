import Foundation
import SenseCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import ProviderRouting
import MacNerves

// Blueprint: | `InlineInteractionCoordinator+ChatLifecycle.swift` | `InlineInteractionCoordinator`; Verify control effects. |

extension InlineInteractionCoordinator {
    nonisolated static func answeredRepeatKey(_ interaction: InlineInteraction) -> String? {
        guard interaction.kind != .choose else { return nil }
        switch interaction.state {
        case .declined: return "declined|" + Self.askKey(interaction)
        case .failed(let reason): return "failed|\(reason)|" + Self.askKey(interaction)
        default: return nil
        }
    }

    private static func collapsingAnsweredRepeats(
        _ pairs: [(rowID: String, interaction: InlineInteraction)]
    ) -> (pairs: [(rowID: String, interaction: InlineInteraction)], counts: [String: Int]) {
        var kept: [(rowID: String, interaction: InlineInteraction)] = []
        var counts: [String: Int] = [:]
        var index = 0
        while index < pairs.count {
            guard let key = answeredRepeatKey(pairs[index].interaction) else {
                kept.append(pairs[index])
                index += 1
                continue
            }
            var end = index
            while end + 1 < pairs.count, answeredRepeatKey(pairs[end + 1].interaction) == key { end += 1 }
            let survivor = pairs[end]
            kept.append(survivor)
            if end > index { counts[survivor.interaction.id] = end - index + 1 }
            index = end + 1
        }
        return (kept, counts)
    }

    public struct CollapsedCards: Sendable {
        public var pairs: [(rowID: String, interaction: InlineInteraction)]
        public var counts: [String: Int]
        public var foldedCount: Int

        public var heading: String {
            let cards = pairs.count == 1 ? "1 card" : "\(pairs.count) cards"
            return foldedCount > 0 ? "\(cards), \(foldedCount) folded" : cards
        }
    }

    public static func collapsedCards(
        _ pairs: [(rowID: String, interaction: InlineInteraction)]
    ) -> CollapsedCards {
        let collapsed = collapsingAnsweredRepeats(pairs)
        return CollapsedCards(
            pairs: collapsed.pairs,
            counts: collapsed.counts,
            foldedCount: max(0, pairs.count - collapsed.pairs.count)
        )
    }

    private nonisolated static func askKey(_ interaction: InlineInteraction) -> String {
        if interaction.kind == .permission, let grant = interaction.grant { return grant }
        return "\(interaction.kind.rawValue)|\(interaction.target)|\(interaction.mode?.rawValue ?? "")"
    }

    public func selectionForReturn(_ interaction: InlineInteraction) async throws -> String? {
        guard interaction.kind == .modelChoice else { return interaction.target }
        let router = ProviderRouter(dataRoot: dataRoot)
        let snapshot = try await router.checkedRoutingSnapshotReadOnly()
        let surfaces = ProviderSurfaceGroups.all
            .first { $0.id == interaction.target }?.surfaces ?? [interaction.target]
        for surface in surfaces {
            if let model = ProviderRoutingSurfaceLookup.value(snapshot.preferences, surface)?.model,
               !model.isEmpty, let provider = ProviderRoutingSurfaceLookup.value(snapshot.activeProviders, surface),
               !provider.isEmpty {
                return InlineInteractionRegistry.modelOptionID(providerID: provider, modelID: model)
            }
        }
        return nil
    }

    public func runControl(
        _ interaction: InlineInteraction, descriptor: InlineInteractionDescriptor,
        sessionID: String, value: String?, choice: String?, values: [String: String],
        fullSetup: Bool, turn: Turn, controls: any InlineInteractionControlPort,
        present: @MainActor (InlineInteractionDescriptor.Control) async throws -> Void,
        watch: @MainActor () -> Void, refresh: @MainActor () async -> Void
    ) async throws -> WireFailure? {
        func finish(selection: String?, error: String? = nil, note: String? = nil) async -> WireFailure? {
            let secrets = values.values.map { Data($0.utf8) } + (value.map { [Data($0.utf8)] } ?? [])
            let failure = await completeControl(interaction.id, sessionID: sessionID, expectedRevision: interaction.revision, selection: selection,
                scope: nil, setupError: error.map { FaceSecretRedaction.text($0, secrets: secrets) },
                note: note.map { FaceSecretRedaction.text($0, secrets: secrets) }, door: "mac", secrets: secrets)
            await refresh()
            return failure
        }
        func finishEffect() async -> WireFailure? {
            let effect = await applyControlEffect(interaction, sessionID: sessionID, descriptor: descriptor,
                values: values, controls: controls)
            if effect.watch {
                watch()
                return nil
            }
            return await finish(selection: descriptor.target, error: effect.error, note: effect.note)
        }
        switch descriptor.control {
        case .internetAccounts:
            do {
                _ = try await MacIntegrationPermissionStore(dataRoot: dataRoot).setWithReceipt(
                    integrationId: "mail", read: true, write: nil, actionID: "\(interaction.id)-mail",
                    surface: "inline_card", provenance: .local(), onlyAddingAxes: true)
            } catch {
                return await finish(selection: nil, error: error.localizedDescription)
            }
            let readiness = await platform.mailReadiness(check: true)
            if readiness.status == "ready" {
                return await finish(selection: "mail")
            }
            watch()
            if readiness.status == "needs_setup" { try await present(.internetAccounts) }
        case .chromeSetup:
            if !controls.chromeControlEnabled, !controls.fullMacGrantIsActive {
                try await controls.enableChromeControl()
            }
            if await completeIfVerified(id: interaction.id, sessionID: sessionID, expectedRevision: interaction.revision) {
                await refresh()
                return nil
            }
            if let error = await controls.setUpChromeControl(turn: turn) {
                return await finish(selection: "chrome", error: error)
            } else {
                watch()
            }
        case .connectorManualToken where !fullSetup && !values.isEmpty:
            return await finishEffect()
        case .providerAPIKey:
            do {
                try await controls.openProviderEntry(provider: descriptor.target, dataRoot: dataRoot)
                _ = try await returnToPending(interaction, sessionID: sessionID)
                await refresh()
            } catch { return await finish(selection: nil, error: error.localizedDescription) }
        case .macPermissionGrant, .capabilityFlag:
            return await finishEffect()
        case .keyring:
            var refused: String? = "This card carries no secret to keep."
            let name = String(interaction.target.dropFirst("secret:".count))
            if interaction.secret?.remove == true {
                do { try await Keyring.forget(name); refused = nil } catch { refused = "\(name) could not be removed: \(error.localizedDescription)" }
            } else if let ask = interaction.secret {
                let id = interaction.id
                refused = await NativeOAuthFlow.grantSecret(name, ask: ask, pasted: value, open: {
                    do {
                        guard let current = try await self.interaction(id: id, sessionID: sessionID) else { return false }
                        return current.state == .running && current.revision == interaction.revision
                    } catch {
                        await self.recordControlFailure(id, error: error)
                        return false
                    }
                }, shown: refresh)
            }
            return await finish(selection: interaction.target, error: refused)
        case .providerGroupModel:
            if choice == InlineInteractionRegistry.persistentChoiceOptionID {
                try await present(.providerGroupModel)
            } else if let picked = choice, !picked.isEmpty {
                await completeModelChoice(interaction, picked: picked,
                    sessionID: sessionID, door: "mac", controls: controls)
                await refresh()
            } else {
                try await present(.providerGroupModel)
            }
        case .inlineChoice:
            return await finish(selection: choice)
        case .pairDevice where interaction.pairingPhone != nil:
            do { try await pairPhone(interaction.pairingPhone ?? "") }
            catch { return await finish(selection: nil, error: error.localizedDescription) }
            return await finish(selection: interaction.target)
        case .pairDevice, .connectorManualToken, .trustPostureRequired:
            try await present(descriptor.control)
        case .unavailable, .unknown:
            break
        }
        return nil
    }

    func applyControlEffect(
        _ interaction: InlineInteraction, sessionID: String, descriptor: InlineInteractionDescriptor, values: [String: String],
        controls: any InlineInteractionControlPort) async -> (error: String?, note: String?, watch: Bool) {
        switch descriptor.control {
        case .connectorManualToken:
            let outcome = await controls.saveConnectorCredentials(connector: descriptor.target, values: values, dataRoot: dataRoot)
            return (outcome.error, outcome.note, false)
        case .macPermissionGrant:
            do { return (nil, nil, try await grantPermissions(interaction, sessionID: sessionID, controls: controls)) }
            catch { return (error.localizedDescription, nil, false) }
        case .capabilityFlag:
            do { return (nil, nil, try await setCapabilityFlag(interaction, controls: controls)) }
            catch { return (error.localizedDescription, nil, false) }
        default: return (nil, nil, false)
        }
    }

    public func settleOrReopen(_ id: String, sessionID: String, expectedRevision: Int, selection: String? = nil,
                                      scope: InlineInteraction.Scope? = nil) async {
        guard !(await completeIfVerified(id: id, sessionID: sessionID, expectedRevision: expectedRevision,
                                         selection: selection, scope: scope)) else { return }
        do {
            if let current = try await interaction(id: id, sessionID: sessionID),
               current.revision == expectedRevision, case .running = current.state {
                _ = try await returnToPending(current, sessionID: sessionID)
            }
        } catch {
            recordControlFailure(id, error: error)
        }
    }

    private func grantPermissions(
        _ interaction: InlineInteraction, sessionID: String,
        controls: any InlineInteractionControlPort) async throws -> Bool {
        let mode = interaction.mode
        let categories = interaction.allTargets.filter(InlineInteractionRegistry.isMacControlCategory)
        for capability in interaction.allTargets where MacIntegrationID.all.contains(capability) && !categories.contains(capability) {
            _ = try await MacIntegrationPermissionStore(dataRoot: dataRoot).setWithReceipt(
                integrationId: capability,
                read: MacIntegrationID.supportsRead(capability) && (mode?.wantsRead ?? true),
                write: MacIntegrationID.supportsWrite(capability) && (mode?.wantsWrite ?? true),
                actionID: "\(interaction.id)-\(capability)", surface: "inline_card", provenance: .local(), onlyAddingAxes: true)
        }
        if !categories.isEmpty {
            try await controls.grantMacControlCategories(categories, dataRoot: dataRoot, logTag: "interaction")
        }
        return try await presentPermissions(interaction, sessionID: sessionID, passed: []) != nil
    }

    private func presentPermissions(_ card: InlineInteraction, sessionID: String, passed: Set<String>) async throws -> InlineInteraction.WaitingOn? {
        presentedPanes[card.id] = nil
        let allowed = try await macOSAllowed(card)
        guard !allowed.isEmpty else { return nil }
        let setup = await isGrantSetup(card)
        let step = try await platform.askMacOSForCard(allowed, mode: card.mode, passed: passed, setup: setup)
        let next: InlineInteraction.WaitingOn?
        if let pane = step.pane { next = .target(pane) }
        else { next = await SystemPermissionPreflight.waitingOn(allowed, mode: card.mode, passed: step.answered) }
        guard let next else { return nil }
        let answered = step.answered.isEmpty ? nil : step.answered.sorted()
        if next != card.waitingOn || answered != card.answeredGrants {
            var moved = card
            moved.waitingOn = next
            moved.answeredGrants = answered
            moved.revision += 1
            if next == .restart { try await Birth.lookBeforeRestart(moved, in: sessionID, dataRoot: dataRoot) }
            try await persist(moved, sessionID: sessionID, ifRevision: card.revision)
        }
        presentedPanes[card.id] = step.pane
        return next
    }

    func macOSAllowed(_ interaction: InlineInteraction) async throws -> [String] {
        let granted: [String: MacIntegrationPermission]
        if interaction.allTargets.contains(where: { MacIntegrationID.all.contains($0) }) {
            granted = try await MacIntegrationPermissionStore(dataRoot: dataRoot).currentChecked()
        } else { granted = [:] }
        var allowed: [String] = []
        for capability in interaction.allTargets {
            if !MacIntegrationID.all.contains(capability), !InlineInteractionRegistry.isMacControlCategory(capability) {
                if SystemPermissionPreflight.cardSettingsCapability(capability) != nil { allowed.append(capability) }
            } else if InlineInteractionRegistry.isMacControlCategory(capability) {
                let permitted = try await Task.detached {
                    try InlineInteractionRegistry.macControlCategoryAllowed(capability, dataRoot: self.dataRoot)
                }.value
                if permitted { allowed.append(capability) }
            } else if (granted[capability]?.read ?? false) || (granted[capability]?.write ?? false) {
                allowed.append(capability)
            }
        }
        return allowed
    }

    public func setCapabilityFlag(
        _ interaction: InlineInteraction,
        controls: any InlineInteractionControlPort) async throws -> Bool {
        guard let flag = InlineInteractionRegistry.capabilityFlags[interaction.target] else {
            return false
        }
        try await controls.grantCapabilityFlag(policyKey: flag.policyKey, dataRoot: dataRoot, logTag: "interaction")
        guard flag.id == "screen_capture", controls.screenCaptureEnabled else { return false }
        _ = try await platform.askMacOSForCard([flag.id], mode: nil, passed: [], setup: false)
        return await SystemPermissionPreflight.cardBlockReason([flag.id], mode: nil, requiresLaunch: true) != nil
    }

    public func saveModelSelection(target: String, picked: String, controls: any InlineInteractionControlPort) async throws {
        guard let group = ProviderSurfaceGroups.all.first(where: { $0.id == target }) else {
            throw ProviderRoutingError.invalidRequest
        }
        guard let option = InlineInteractionRegistry.splitModelOptionID(picked) else {
            throw ToolFailureError("This model choice does not name its account. Choose a current account-qualified model option in Providers.",
                effects: .none, code: "model_choice_identity_unavailable")
        }
        try await controls.saveProviderGroupSelection(group: group, providerID: option.providerID,
            model: option.modelID)
    }

    public func answerModelChoice(
        _ card: InlineInteraction, sessionID: String, picked: String, scope: InlineInteraction.Scope?,
        attribution: String? = nil, door: String? = nil, controls: @MainActor () -> (any InlineInteractionControlPort)?) async throws -> InlineInteraction {
        let running = try await begin(id: card.id, sessionID: sessionID, expectedRevision: card.revision)
        return try await settleModelChoice(card, sessionID: sessionID, picked: picked, scope: scope,
            expectedRevision: running.revision, attribution: attribution, door: door, controls: controls())
    }

    public func completeModelChoice(
        _ interaction: InlineInteraction, picked: String, sessionID: String, door: String? = nil,
        controls: any InlineInteractionControlPort) async {
        do {
            _ = try await settleModelChoice(interaction, sessionID: sessionID, picked: picked,
                scope: interaction.primaryScope ?? .persistent, expectedRevision: interaction.revision, door: door, controls: controls)
        } catch { recordControlFailure(interaction.id, error: error) }
    }

    private func settleModelChoice(
        _ card: InlineInteraction, sessionID: String, picked: String, scope: InlineInteraction.Scope?,
        expectedRevision: Int? = nil, attribution: String? = nil, door: String? = nil,
        controls: (any InlineInteractionControlPort)?) async throws -> InlineInteraction {
        let current = try await require(id: card.id, sessionID: sessionID)
        try checkRevision(current, expectedRevision)
        guard case .running = current.state else { throw ResolveError.alreadySettled(current.state.name) }
        var setupError: String?
        if (scope ?? .persistent) == .persistent {
            do {
                guard let controls else {
                    throw NSError(domain: "InteractionCard", code: 2, userInfo: [NSLocalizedDescriptionKey: "The Mac's controls are unavailable."])
                }
                try await saveModelSelection(target: card.target, picked: picked, controls: controls)
            } catch { setupError = error.localizedDescription }
        }
        return try await complete(id: card.id, sessionID: sessionID, selection: picked, scope: scope,
            expectedRevision: expectedRevision, attribution: attribution, setupError: setupError, door: door, turn: nil)
    }

    private func completeControl(
        _ id: String, sessionID: String, expectedRevision: Int, selection: String?, scope: InlineInteraction.Scope?,
        setupError: String?, note: String?, door: String? = nil, secrets: [Data]) async -> WireFailure? {
        do {
            _ = try await complete(id: id, sessionID: sessionID, selection: selection, scope: scope, expectedRevision: expectedRevision,
                setupError: setupError, note: note, door: door, turn: nil)
        } catch {
            recordControlFailure(id, error: error)
            return WireFailure(code: "card_settlement_failed", message: "The request could not finish settling.",
                cause: FaceSecretRedaction.text(error.localizedDescription, secrets: secrets), effects: .known)
        }
        return nil
    }

    @discardableResult
    public func walk(id: String, sessionID: String, asking: Bool = false) async -> Bool {
        guard !Task.isCancelled, asking || presentedPanes[id] != nil else { return false }
        let current: InlineInteraction
        do { current = try await require(id: id, sessionID: sessionID) }
        catch { recordControlFailure(id, error: error); return false }
        guard current.kind == .permission, case .running = current.state,
              await Self.descriptor(for: current, dataRoot: dataRoot).control == .macPermissionGrant else { return false }
        var passed = Set(current.answeredGrants ?? [])
        if asking {
            begunHere.insert(id)
            if case .target(let target)? = current.waitingOn, passed.contains(target) { passed.removeAll() }
            if current.waitingOn == .restart { passed.removeAll() }
        } else {
            guard platform.canPresentPermissions, let pane = presentedPanes[id],
                  current.waitingOn == .target(pane) else { return false }
            passed.insert(pane)
        }
        do {
            let next = try await presentPermissions(current, sessionID: sessionID, passed: passed)
            return presentedPanes[id] == nil && next != .restart
        } catch {
            do { _ = try await complete(id: id, sessionID: sessionID, expectedRevision: current.revision,
                                        setupError: error.localizedDescription, turn: nil) }
            catch { recordControlFailure(id, error: error) }
            return false
        }
    }

    func recordControlFailure(_ id: String, error: any Error) {
        if let error = error as? ResolveError, case .staleRevision = error { return }
        nativeLog("[interaction] a step of card %@ failed; it stands as it was: %@", id, TurnSecretRedactor.redactText(error.localizedDescription))
    }
}

extension InlineInteractionCoordinator {
    public func observeGrants() async {
        guard generation == nil, !Task.isCancelled else { return }
        let identity = UUID()
        generation = identity
        let (changes, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        wake = continuation
        let permissions = self.platform.permissionChanges()
        let source = Task {
            defer { continuation.finish() }
            for await _ in permissions {
                guard !Task.isCancelled else { return }
                continuation.yield(())
            }
        }
        continuation.yield(())
        await withTaskCancellationHandler {
            for await _ in changes {
                guard current(identity) else { return }
                await recheckGrants(identity)
            }
        } onCancel: {
            continuation.finish()
        }
        await settle { @MainActor [self] in
            source.cancel()
            await source.value
            continuation.finish()
            if self.generation == identity {
                self.generation = nil
                self.wake = nil
                self.presentedPanes = [:]
                self.grantWatches = [:]
                self.refreshers = [:]
            }
        }
    }

    private func current(_ identity: UUID) -> Bool {
        generation == identity && !Task.isCancelled
    }

    public func watchUntilGranted(_ id: String, sessionID: String, refresh: @escaping @MainActor () async -> Void) {
        grantWatches[id] = (id, sessionID)
        refreshers[id] = refresh
        if presentedPanes[id] == nil { wake?.yield(()) }
    }

    private func recheckGrants(_ identity: UUID) async {
        let watched = grantWatches
        var waiting = watched
        let cards: [(id: String, sessionID: String)]
        do { cards = try await self.platform.openInteractionCards() }
        catch {
            nativeLog("[interaction] open permission cards could not be read; none was settled: %@", error.localizedDescription)
            return
        }
        for card in cards {
            let key = card.id
            if waiting[key] != nil { continue }
            guard current(identity) else { return }
            let found: InlineInteraction?
            do { found = try await self.interaction(id: card.id, sessionID: card.sessionID) }
            catch {
                self.recordControlFailure(card.id, error: error)
                continue
            }
            guard let current = found, current.state.isOpen,
                  current.kind == .permission || current.kind == .connector && current.target == "chrome" else { continue }
            guard self.current(identity) else { return }
            waiting[key] = (card.id, card.sessionID)
        }
        var settled = false
        var completed: [@MainActor () async -> Void] = []
        for (key, card) in waiting {
            guard current(identity) else { return }
            var complete = await self.completeIfVerified(id: card.id, sessionID: card.sessionID)
            if !complete, watched[key] != nil, await self.walk(id: card.id, sessionID: card.sessionID) {
                complete = await self.completeIfVerified(id: card.id, sessionID: card.sessionID)
            }
            if complete {
                guard current(identity) else { return }
                presentedPanes[key] = nil
                grantWatches[key] = nil
                if let refresh = refreshers.removeValue(forKey: key) { completed.append(refresh) }
                settled = true
            } else { InlineInteractionDelivery.notify(sessionID: card.sessionID, dataRoot: dataRoot) }
        }
        guard settled, current(identity) else { return }
        await self.platform.refreshInteractionInbox()
        for refresh in completed {
            guard current(identity) else { return }
            await refresh()
        }
    }
}
