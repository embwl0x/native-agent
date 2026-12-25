import SenseCore
import Foundation
import MindCore
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import ProviderRouting
import DeskCore
// Blueprint: | `InlineInteractionCoordinator+Verification.swift` | Canonical owners alone confirm completion. |
extension InlineInteractionCoordinator {
    public func settleProviderRequests() async {
        let rows: [InboxItemRecord]
        do { rows = try await ForPerson.at(dataRoot).inbox() }
        catch {
            recordControlFailure("provider-requests", error: error)
            return
        }
        for row in rows where row.source == InlineInteractionDelivery.source {
            do {
                let pointer = try InlineInteractionDelivery.Pointer(item: row)
                guard let card = try await interaction(id: pointer.interactionID, sessionID: pointer.sessionID),
                      card.asksForAccount, card.state.isOpen || card.state.failureReason != nil else { continue }
                try await settleProviderRequest(card, sessionID: pointer.sessionID)
            } catch { recordControlFailure(row.id, error: error) }
        }
    }

    func settleProviderRequest(_ card: InlineInteraction, sessionID: String) async throws {
        let selection = try await selectionForReturn(card)
        _ = await completeIfVerified(id: card.id, sessionID: sessionID, selection: selection, includeRetryable: true)
    }

    enum Verification: Sendable {
        case success(InlineInteraction.Outcome)
        case failure(String)
    }
    @discardableResult
    public func completeIfVerified(
        id: String,
        sessionID: String,
        expectedRevision: Int? = nil,
        selection: String? = nil,
        scope: InlineInteraction.Scope? = nil,
        includeRetryable: Bool = false,
        continuesStopped: Bool = false,
        checkMail: Bool = true) async -> Bool {
        let current: InlineInteraction
        do {
            guard let found = try await interaction(id: id, sessionID: sessionID) else { return true }
            current = found
        } catch {
            recordControlFailure(id, error: error)
            return false
        }
        guard current.state.isOpen || (current.state.isRetryable && (includeRetryable || (current.kind == .apiKey && current.secret == nil)))
        else { return current.state.isTerminal }
        if let expectedRevision, current.revision != expectedRevision { return true }
        guard !Task.isCancelled else { return false }
        let picked = selection ?? current.target
        if current.kind == .modelChoice, let baseline = current.modelAtStart, picked == baseline { return false }
        guard case .success(let outcome) = await verify(
            current, selection: picked, scope: scope, checkMail: checkMail
        ) else { return false }
        do {
            return try await finish(current, verification: .success(outcome), sessionID: sessionID,
                                    continuesStopped: continuesStopped, door: "owner_readback", turn: nil).state.outcome != nil
        } catch let error as ResolveError {
            if case .staleRevision = error { return true }
            recordControlFailure(id, error: error)
            return false
        } catch {
            recordControlFailure(id, error: error)
            return false
        }
    }
    public func verifiedSetupSummary(
        _ interaction: InlineInteraction) async -> String? {
        guard interaction.state.isOpen, interaction.continuationFailure == nil else { return nil }
        switch interaction.kind {
        case .connector, .permission, .apiKey, .capability: break
        default: return nil
        }
        guard case .success(let outcome) = await verify(
            interaction, selection: interaction.target, scope: nil,
            checkMail: false
        ) else { return nil }
        return outcome.summary
    }
    func verify(
        _ interaction: InlineInteraction,
        selection: String?,
        scope: InlineInteraction.Scope?,
        checkMail: Bool = true
    ) async -> Verification {
        switch interaction.kind {
        case .connector:
            return await verifyConnector(interaction, checkMail: checkMail)
        case .permission:
            return await verifyPermission(interaction)
        case .modelChoice:
            return await verifyModelChoice(interaction, selection: selection, scope: scope)
        case .apiKey where interaction.secret != nil:
            return await Task.detached { Self.verifySecret(interaction) }.value
        case .apiKey:
            return await verifyProviderConnection(interaction)
        case .capability:
            return await verifyCapability(interaction)
        case .choose:
            guard let picked = selection,
                  let option = interaction.options.first(where: { $0.id == picked })
            else {
                return .failure("That isn't one of the options.")
            }
            return .success(.init(selection: option.id, summary: option.label))
        case .unknown:
            return .failure("This build doesn't know that kind of request.")
        }
    }

    private func verifyConnector(
        _ interaction: InlineInteraction, checkMail: Bool
    ) async -> Verification {
        if interaction.target == "mail" {
            let readiness = await platform.mailReadiness(check: checkMail)
            guard readiness.status == "ready" else {
                if let next = readiness.next { return .failure(next) }
                return .failure(readiness.word)
            }
            let summary = "Mail connected" + (readiness.next.map { ". " + $0 } ?? "")
            return .success(.init(selection: "mail", summary: summary))
        }
        if interaction.target == "chrome" {
            let status: (enabled: Bool, connected: Bool)
            do { status = try await platform.chromeConnectionStatus() }
            catch { return .failure(TurnSecretRedactor.redactText(error.localizedDescription)) }
            guard status.enabled, status.connected else {
                return .failure("Chrome isn't connected yet. "
                    + platform.chromeSteps)
            }
            return .success(.init(selection: "chrome", summary: "Chrome connected"))
        }
        if interaction.target == "iphone" {
            guard let owner = try? engine.resolve().sync.owner, let phones = await owner.pairedPhones.checkedPhones() else {
                return .failure("I couldn’t check the paired phones on this Mac. Open Connectors → iPhone.")
            }
            let standing = owner.bridge.standing(of: phones)
            if standing.pairedElsewhere == true { return .failure(Self.movePhoneHere) }
            if let phone = interaction.pairingPhone {
                guard phones.contains(where: { $0.id == phone && $0.status == .paired }) else {
                    return .failure("That iPhone isn't paired. Open NativeAgent on it and tap Connect to ask again.")
                }
                return .success(.init(selection: "iphone", summary: "Paired. The iPhone confirms as soon as it hears from this Mac"))
            }
            guard standing.canApprove else {
                if standing.confirming > 0, standing.waiting == 0 { return .failure(standing.line) }
                let step = standing.waiting > 0 ? NAPairingConfirmation.pending : NAPairingConfirmation.start
                return .failure(standing.line + " " + step)
            }
            return .success(.init(selection: "iphone", summary: "iPhone can approve"))
        }
        let target = ConnectorSetup.canonicalID(interaction.target)
        let records: [InlineInteractionConnectorStatus]
        do { records = try await platform.connectorRecords() }
        catch { return .failure(TurnSecretRedactor.redactText(error.localizedDescription)) }
        guard let record = records.first(where: {
            ConnectorSetup.canonicalID($0.id) == target
        }) else {
            return .failure("\(interaction.title) isn't in Connectors on this Mac.")
        }
        let name = await Task.detached { InlineInteractionRegistry.connectorDisplayName(target, dataRoot: self.dataRoot) }.value
        guard record.authState == "connected"
            || (target == "telegram" && record.authState == "configured" && record.healthStatus != "disabled")
        else {
            return .failure(
                "\(name) still isn't connected."
            )
        }
        return .success(.init(
            selection: target,
            summary: "\(name) connected"
        ))
    }

    private func verifyPermission(
        _ interaction: InlineInteraction) async -> Verification {
        let granted: [String: MacIntegrationPermission]
        if interaction.allTargets.contains(where: { MacIntegrationID.all.contains($0) }) {
            do { granted = try await MacIntegrationPermissionStore(dataRoot: dataRoot).currentChecked() }
            catch { return .failure(error.localizedDescription) }
        } else { granted = [:] }
        var missing: [String] = []
        for capability in interaction.allTargets {
            if capability == "applescript" || capability == "automation" {
                return .failure("I need the name of the app you want me to control.")
            }
            if InlineInteractionRegistry.isMacControlCategory(capability) {
                do {
                    let allowed = try await Task.detached {
                        try InlineInteractionRegistry.macControlCategoryAllowed(capability, dataRoot: self.dataRoot)
                    }.value
                    if !allowed { missing.append(capability) }
                } catch { return .failure(error.localizedDescription) }
                continue
            }
            if !MacIntegrationID.all.contains(capability), SystemPermissionPreflight.cardSettingsCapability(capability) != nil { continue }
            let read = granted[capability]?.read == true, write = granted[capability]?.write == true
            let allowed = switch interaction.mode {
            case .read: read
            case .write: write
            case .readWrite, .none: (!MacIntegrationID.supportsRead(capability) || read) && (!MacIntegrationID.supportsWrite(capability) || write)
            }
            if !allowed { missing.append(capability) }
        }
        guard missing.isEmpty else {
            let names = missing.map(InlineInteractionRegistry.macCapabilityDisplayName)
            return .failure("I still need access to \(InlineInteractionRegistry.englishList(names)) in Trust.")
        }
        let targets = SystemPermissionPreflight.frictionOrder(interaction.allTargets)
        let setup = if interaction.state == .running { await isGrantSetup(interaction) } else { false }
        let readings = await SystemPermissionPreflight.cardReadings(targets, mode: interaction.mode, throughFirstDenial: !setup)
        let answered = setup && everyGrantAnswered(interaction, readings: readings)
        if !answered, let blocked = SystemPermissionPreflight.cardBlockReason(readings, requiresLaunch: true) {
            return .failure(blocked)
        }
        let limited = readings.contains { $0.reading.limit != nil }
        if answered || limited {
            let selection = answered && interaction.allTargets.count == 1 ? nil : interaction.target
            var outcome = InlineInteraction.Outcome(selection: selection, summary: settledGrants(interaction, readings: readings))
            if limited { outcome.limited = true }
            return .success(outcome)
        }
        let names = interaction.allTargets.map(InlineInteractionRegistry.macCapabilityDisplayName)
        return .success(.init(selection: interaction.target, summary: "\(InlineInteractionRegistry.englishList(names)) allowed"))
    }

    private func verifyModelChoice(
        _ interaction: InlineInteraction, selection: String?, scope: InlineInteraction.Scope?) async -> Verification {
        let resolvedScope = scope ?? interaction.primaryScope ?? .persistent
        guard let picked = selection, !picked.isEmpty else {
            return .failure("No model was chosen.")
        }
        guard let qualified = InlineInteractionRegistry.splitModelOptionID(picked) else {
            return .failure("This model choice does not name its account. Choose an account-qualified model in Providers.")
        }
        let model = qualified.modelID
        if resolvedScope == .thisRequestOnly {
            return .success(.init(
                selection: picked,
                summary: "Using \(model) for this one",
                scope: .thisRequestOnly
            ))
        }
        let router = ProviderRouter(dataRoot: dataRoot)
        let snapshot: ProviderRoutingSnapshot
        do { snapshot = try await router.checkedRoutingSnapshotReadOnly() }
        catch { return .failure(TurnSecretRedactor.redactText(error.localizedDescription)) }
        let group = ProviderSurfaceGroups.all.first { $0.id == interaction.target }
        let surfaces = group?.surfaces ?? [interaction.target]
        let matched = surfaces.contains { surface in
            ProviderRoutingSurfaceLookup.value(snapshot.preferences, surface)?.model == model
                && ProviderRoutingSurfaceLookup.value(snapshot.activeProviders, surface) == qualified.providerID
        }
        guard matched else {
            return .failure("\(group?.title ?? interaction.target) isn't on \(model) yet.")
        }
        return .success(.init(
            selection: picked,
            summary: "\(group?.title ?? interaction.target) now uses \(model)",
            scope: .persistent
        ))
    }

    private func verifyProviderConnection(
        _ interaction: InlineInteraction) async -> Verification {
        let target = InlineInteractionRegistry.canonicalProviderID(interaction.target)
        let providers: [InlineInteractionProviderStatus]
        do { providers = try await platform.providers() }
        catch { return .failure(TurnSecretRedactor.redactText(error.localizedDescription)) }
        guard let provider = providers.first(where: { $0.providerID == target }) else {
            return .failure("No provider named \(interaction.target).")
        }
        guard provider.eligible, provider.authState == "ready" else {
            return .failure("\(provider.displayName)'s saved connection is not verified yet. Test the connection in Providers on the Mac.")
        }
        let model = provider.defaultModel ?? provider.firstModel
        return .success(.init(
            selection: provider.providerID,
            summary: model.map { "Connected \u{00B7} \($0) ready" } ?? "\(provider.displayName) ready"
        ))
    }

    private func verifyCapability(
        _ interaction: InlineInteraction) async -> Verification {
        guard let flag = InlineInteractionRegistry.capabilityFlags[interaction.target] else {
            return .failure("That isn't a switch this build has.")
        }
        let policy: [String: JSONValue]
        do { policy = try await TrustCenter(dataRoot: self.dataRoot).loadTrustPolicyChecked() }
        catch { return .failure("Trust policy is unavailable: \(error.localizedDescription)") }
        guard case .object(let block)? = policy[flag.policyBlock],
              block[flag.policyKey] == .bool(true)
        else {
            return .failure("\(flag.displayName) is still off.")
        }
        if let blocked = await SystemPermissionPreflight.cardBlockReason([flag.id], mode: nil, requiresLaunch: true) {
            return .failure(blocked)
        }
        return .success(.init(
            selection: flag.id,
            summary: "\(flag.displayName) on"
        ))
    }

    private nonisolated static func verifySecret(_ interaction: InlineInteraction) -> Verification {
        let name = String(interaction.target.dropFirst("secret:".count))
        let kept: Keyring.Entry?
        do { kept = try Keyring.entry(name) }
        catch { return .failure("The keyring could not be read, so whether \(name) is kept is unknown. Try again.") }
        if interaction.secret?.remove == true {
            return kept == nil ? .success(.init(selection: interaction.target, summary: "\(name) removed"))
                : .failure("\(name) is still kept.")
        }
        guard let ask = interaction.secret, let kept, kept.at >= interaction.createdAt else {
            return .failure("\(name) isn't kept yet.")
        }
        do {
            guard try Keyring.granted(kept, ask) else {
                return .failure("\(name) is kept, but not the way this asks for it.")
            }
        } catch { return .failure(TurnSecretRedactor.redactText(error.localizedDescription)) }
        return .success(.init(selection: interaction.target, summary: "\(name) kept \u{00B7} for \(ask.line)"))
    }
}
