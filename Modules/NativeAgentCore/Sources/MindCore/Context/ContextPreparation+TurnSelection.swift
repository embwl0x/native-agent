import Foundation
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
import DeskCore
import CryptoKit
import GRDB
// Blueprint: | `ContextPreparation+TurnSelection.swift` | turn leases, authorization, precoverage and verified delivery |

extension ContextPreparation {
    struct GenerationDerivedCacheKey: Hashable, Sendable {
        let generationID: Int64
        let generationSourceFingerprint: String
        let surface: String
        let personaID: String
        let mirrorSourceFingerprint: String
        let kernelPersonaID: String
        let kernelSurface: String
        let kernelSourceFingerprint: String
        let stableIncludedDocumentIDs: [String]
        let allowedPrivacy: [String]
        let userMemoryCore: [String]
        let memoryRecallDisabled: Bool
        let livedRecallDisabled: Bool
        let excludedSourceOwners: Set<String>

        init(
            generation: ContextStoredGeneration,
            request: ContextTurnRequest,
            mirror: RequiredDocumentMirror,
            kernel: StablePromptKernel,
            excludedSourceOwners: Set<String>
        ) {
            generationID = generation.generation.id
            generationSourceFingerprint = generation.generation.sourceFingerprint
            surface = request.surface.rawValue
            personaID = mirror.personaID.rawValue
            mirrorSourceFingerprint = mirror.sourceFingerprint
            kernelPersonaID = kernel.key.personaID.rawValue
            kernelSurface = kernel.key.surfaceVariant.rawValue
            kernelSourceFingerprint = kernel.key.sourceFingerprint
            stableIncludedDocumentIDs = kernel.includedDocumentIDs.map(\.rawValue)
            allowedPrivacy = request.allowedPrivacy.map(\.rawValue).sorted()
            userMemoryCore = request.userMemoryCore
            memoryRecallDisabled = !request.memoryRecallEnabled
            livedRecallDisabled = !request.livedRecallEnabled
            self.excludedSourceOwners = excludedSourceOwners
        }
    }

    struct GenerationDerivedTurnState: Sendable {
        let allowedSourceIDs: Set<ContextSourceID>
        let precoveredSourceIDs: Set<ContextSourceID>
        let protectedAgreementAtomIDs: Set<ContextAtomID>
        let memoryPersonaPrefix: String?
        let slotScopedMemorySourceCount: Int
    }

    private func generationDerivedTurnState(
        generation: ContextStoredGeneration,
        request: ContextTurnRequest,
        mirror: RequiredDocumentMirror,
        kernel: StablePromptKernel
    ) throws -> (state: GenerationDerivedTurnState, cacheState: ContextSelectionCacheState) {
        let excludedSourceOwners = Set(compiledProjectionProviders.flatMap(\.excludedSourceOwners))
        let key = GenerationDerivedCacheKey(
            generation: generation,
            request: request,
            mirror: mirror,
            kernel: kernel,
            excludedSourceOwners: excludedSourceOwners
        )
        if let cached = generationDerivedCache[key] {
            return (cached, .hit)
        }

        let personaPrefix = ContextPersonaSourceNaming.locatorPrefix(for: mirror.personaID)
        let memoryPersonaPrefix = ContextPersonaSourceNaming.scopedMemoryLocatorPrefix(for: mirror.personaID.rawValue)
        var selectedSources: [ContextStoredSource] = []
        selectedSources.reserveCapacity(generation.sources.count)
        var slotScopedMemorySourceCount = 0
        for source in generation.sources {
            try Task.checkCancellation()
            if excludedSourceOwners.contains(source.descriptor.owner) { continue }
            if !request.memoryRecallEnabled,
               ["nativeagent.memory-v2", "nativeagent.knowledge-graph"].contains(source.descriptor.owner) { continue }
            if !request.memoryRecallEnabled || !request.livedRecallEnabled, source.descriptor.owner == "nativeagent.lived-moments" { continue }
            if source.descriptor.owner == "nativeagent.memory-v2",
               let memoryPersonaPrefix,
               let record = ContextPersonaSourceNaming.memoryRecord(in: source.descriptor.canonicalLocator),
               record.prefix == memoryPersonaPrefix[...] {
                slotScopedMemorySourceCount += 1
            }
            if source.descriptor.permittedSurfaces.contains(request.surface),
               request.allowedPrivacy.contains(source.descriptor.privacy),
               source.descriptor.owner != ContextPersonaSourceNaming.owner
                    || source.descriptor.canonicalLocator.hasPrefix(personaPrefix) {
                selectedSources.append(source)
            }
        }

        let allowedSourceIDs = Set(selectedSources.map(\.descriptor.id))
        var precoveredSourceIDs = Set(selectedSources.lazy.filter { source in
            source.descriptor.owner == ContextPersonaSourceNaming.owner
                && source.descriptor.permittedSurfaces.contains(request.surface)
        }.map(\.descriptor.id))
        if let user = mirror.documents.first(where: { $0.id.rawValue == "USER.md" }),
           user.permitsStablePrefix(on: request.surface) {
            let carried = UserMDAutogenMarkers.userSection(user.text, userMemoryCore: request.userMemoryCore)
            let facts = Set(carried.split(separator: "\n").compactMap { line in
                line.hasPrefix("- ") ? MemoryDisplayText.projectionJoinKey(String(line.dropFirst(2))) : nil
            })
            let factsByCore = Dictionary(grouping: facts, by: \.core)
            let memorySourceIDs = Set(selectedSources.lazy.filter {
                $0.descriptor.owner == "nativeagent.memory-v2"
            }.map(\.descriptor.id))
            for atom in generation.atoms where atom.validToGeneration == nil
                && memorySourceIDs.contains(atom.draft.sourceID) {
                try Task.checkCancellation()
                let body = MemoryDisplayText.projectionJoinKey(MemoryDisplayText.attributed(
                    atom.draft.body, sources: ContextMemoryLead.untrustedSources(for: atom.draft)))
                if factsByCore[body.core]?.contains(where: { $0.isCovered(by: body) }) == true {
                    precoveredSourceIDs.insert(atom.draft.sourceID)
                }
            }
        }

        let protectedAgreementAtomIDs = Set(generation.atoms.lazy.filter { atom in
            atom.validToGeneration == nil
                && ContextCorrectionScope.isStandingAgreement(atom.draft)
                && ContextCorrectionScope.hasTopics(atom.draft)
                && allowedSourceIDs.contains(atom.draft.sourceID)
                && request.allowedPrivacy.contains(atom.draft.privacy)
                && atom.draft.permittedSurfaces.contains(request.surface)
        }.map(\.draft.id))
        let derived = GenerationDerivedTurnState(
            allowedSourceIDs: allowedSourceIDs,
            precoveredSourceIDs: precoveredSourceIDs,
            protectedAgreementAtomIDs: protectedAgreementAtomIDs,
            memoryPersonaPrefix: memoryPersonaPrefix,
            slotScopedMemorySourceCount: slotScopedMemorySourceCount
        )
        generationDerivedCache[key] = derived
        return (derived, .miss)
    }

    func invalidateGenerationDerivedCache() {
        guard !generationDerivedCache.isEmpty else { return }
        generationDerivedCache.removeAll(keepingCapacity: true)
    }

    public func prepareTurn(_ request: ContextTurnRequest) async throws -> ContextPreparedTurn {
        try await prepareTurn(request, associationReader: nil)
    }

    package func rehearseTurn(_ request: ContextTurnRequest) throws {
        guard started, mode == .active, let generation = activeStoredGeneration, let snapshot = arena.currentSnapshot() else { return }
        try Task.checkCancellation()
        _ = try generationInputs(request, generation: generation, snapshot: snapshot)
    }

    private func generationInputs(_ request: ContextTurnRequest, generation: ContextStoredGeneration, snapshot: ContextGenerationSnapshot)
        throws -> (RequiredDocumentMirror, StablePromptKernel, (state: GenerationDerivedTurnState, cacheState: ContextSelectionCacheState)) {
        let surface = ContextSurfaceVariant(rawValue: request.surface.rawValue)
        let candidates = snapshot.requiredDocumentMirrors.filter { $0.kernel(for: surface) != nil }
        let mirror = request.personaIDHint.flatMap { hint in candidates.first { $0.personaID.rawValue == hint } }
            ?? (candidates.count == 1 ? candidates[0] : nil)
        guard let mirror, let kernel = mirror.kernel(for: surface) else {
            throw ContextTurnPreparationError.kernelUnavailable(surface: request.surface, personaIDHint: request.personaIDHint)
        }
        return (mirror, kernel, try generationDerivedTurnState(generation: generation, request: request, mirror: mirror, kernel: kernel))
    }

    package typealias AssociationReader = @Sendable ([String: ContextAtomID], ContextStoredGeneration, NeedSignal) async throws -> (verified: Set<ContextAtomID>, studioAllowed: Bool)

    private func associate(_ direct: ContextPacket, seeds: [ContextAtomID], rowLimit: Int?, need: NeedSignal, generation: ContextStoredGeneration,
                           graph: Result<ContextAssociationGraph, any Error>?, reader: AssociationReader?) async throws -> ContextPacket {
        guard let reader, let graph, !seeds.isEmpty, selector.hasAssociationRoom(in: direct, rowLimit: rowLimit) else { return direct }
        do {
            let graph = try graph.get()
            guard !graph.edges.isEmpty else { return direct }
            let eligible = Set(direct.receipt.eligibility.filter(\.eligible).map(\.atomID))
            let (verified, studioAllowed) = try await reader(graph.records.filter { eligible.contains($0.value) }, generation, need)
            try Task.checkCancellation()
            return selector.addingAssociations(to: direct, seeds: seeds, rowLimit: rowLimit, graph: graph, verified: verified, studioAllowed: studioAllowed,
                                               need: need, generation: generation)
        } catch is CancellationError { throw CancellationError() }
        catch {
            diagnostics("[context-flow] Memory associations unavailable: \(error.localizedDescription)")
            let notice = ContextDegradedSourceNotice(
                sourceID: ContextStableID.source(owner: "nativeagent.knowledge-graph", locator: "knowledge-graph"),
                reason: "Memory associations unavailable.")
            return Self.withholding(.init(unverified: [notice]), from: direct)
        }
    }

    package func prepareTurn(_ request: ContextTurnRequest,
                             associationReader: AssociationReader?) async throws -> ContextPreparedTurn {
        guard started, mode != .off else {
            throw ContextTurnPreparationError.coordinatorNotStarted
        }
        if request.memoryRecallEnabled, !request.userMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let embedding = request.queryEmbedding, embedding.isUsable else {
                throw NativeSemanticQueryError(detail: """
                    The requested semantic readings are unavailable or still pending; no lexical substitution was selected.
                    """)
            }
        }
        if feedbackRestoreFailure != nil { await restoreFeedbackEvents() }
        guard let generation = activeStoredGeneration else {
            reconcileInBackground(reason: "turn_generation_recovery")
            throw ContextTurnPreparationError.generationUnavailable
        }
        let readFailures = sourceReadFailures.values.flatMap { failures in
            failures.map { ContextDegradedSourceNotice(sourceID: $0.key, reason: $0.value) }
        }
        let lease = try arena.acquireSnapshot()
        do {
            let (mirror, kernel, (generationDerived, cacheState)) = try generationInputs(request, generation: generation, snapshot: lease.snapshot)
            if generationDerived.slotScopedMemorySourceCount > 0, let memoryPersonaPrefix = generationDerived.memoryPersonaPrefix {
                diagnostics(
                    "[context-flow] ERROR memory-scope vocabulary drift: "
                    + "\(generationDerived.slotScopedMemorySourceCount) live memory source(s) are scoped by "
                    + "persona SLOT id \"\(mirror.personaID.rawValue)\" (prefix "
                    + "\(memoryPersonaPrefix)). MemoryV2 record persona ids are AGENT NAMES; "
                    + "a slot-id-scoped record means the two vocabularies merged. Memory is "
                    + "deliberately shared across persona slots — re-review that decision "
                    + "before shipping a per-slot memory shard."
                )
            }
            let feedback = try feedbackSnapshot(for: generation)
            let feedbackByAtom = Dictionary(uniqueKeysWithValues: feedback.states.map {
                ($0.atomID, $0)
            })
            var activation = request.cognitiveActivation
            for state in feedback.states where state.temporaryActivation > 0 {
                activation[state.atomID] = max(
                    activation[state.atomID] ?? 0,
                    state.temporaryActivation
                )
            }
            let selection = try Self.selectTurnPacket(
                selector: selector, request: request, generation: generation, snapshot: lease.snapshot,
                derived: generationDerived, cacheState: cacheState, readFailures: readFailures, activation: activation,
                utility: feedbackByAtom.mapValues(\.utility), decay: feedbackByAtom.mapValues(\.decay),
                reachability: feedbackByAtom.mapValues(\.reachability),
                servedTurnsAgo: servedTurnsAgo(sessionID: request.sessionID, recentDeliveryKeys: request.recentDeliveryKeys))
            let verifier = Self.verifier(compiledProjectionProviders, generation: generation, surface: request.surface)
            let associated = try await associate(selection.packet, seeds: selection.seeds, rowLimit: selection.rowLimit, need: selection.need, generation: generation,
                                                 graph: associationGraph, reader: request.memoryRecallEnabled ? associationReader : nil)
            let packet = await Self.verified(associated, by: verifier, in: generation, seeds: selection.seeds)
            let recordsFeedback = !Self.isTestSession(request.sessionID)
            let feedbackHandler: (@Sendable (
                ContextFeedbackSignal,
                [ContextAtomID],
                [String]
            ) async -> Void)?
            if recordsFeedback {
                let textFingerprint = ContextStableID.delivery(text: request.userMessage)
                let selectionFingerprint = request.deliveryKey ?? textFingerprint
                feedbackHandler = { [weak self] signal, atomIDs, evidenceIDs in
                    await self?.recordFeedback(
                        signal: signal,
                        atomIDs: atomIDs,
                        evidenceIDs: evidenceIDs,
                        generationID: generation.generation.id,
                        sessionID: request.sessionID,
                        historyMessageFingerprint: signal == .selection ? selectionFingerprint : textFingerprint
                    )
                }
            } else {
                feedbackHandler = nil
            }
            let providers = compiledProjectionProviders
            let selectionReceiptID = packet.receipt.id
            let deliveryHandler: @Sendable ([ContextPacketItem]) async -> Void = { items in
                await feedbackHandler?(.selection, items.map(\.pointer.atomID), [selectionReceiptID])
                for provider in providers { await provider.didDeliver(items) }
            }
            return ContextPreparedTurn(
                mode: mode,
                kernel: kernel,
                mirror: mirror,
                packet: packet,
                lease: lease,
                generation: generation,
                need: selection.need,
                turnTime: request.turnTime,
                unpursued: feedbackByAtom.compactMapValues { $0.unpursued > 0 ? $0.unpursued : nil },
                budgetExpansion: selection.expansion,
                deliveryHandler: deliveryHandler,
                feedbackHandler: feedbackHandler,
                verifier: verifier
            )
        } catch {
            lease.release()
            throw error
        }
    }

    private static func selectTurnPacket(
        selector: ContextSelector, request: ContextTurnRequest, generation: ContextStoredGeneration,
        snapshot: ContextGenerationSnapshot, derived: GenerationDerivedTurnState, cacheState: ContextSelectionCacheState,
        readFailures: [ContextDegradedSourceNotice],
        activation: [ContextAtomID: Double], utility: [ContextAtomID: Double], decay: [ContextAtomID: Double],
        reachability: [ContextAtomID: Double], servedTurnsAgo: [ContextAtomID: Int]
    ) throws -> (packet: ContextPacket, seeds: [ContextAtomID], rowLimit: Int?, need: NeedSignal, expansion: ContextFlowBudgetExpansion?) {
        let embedding = request.queryEmbedding
        let scope = ContextCorrectionScope.TurnScope(message: request.userMessage, recentTurns: request.recentTurns,
            plainReadings: embedding.map { [$0.values] + $0.ownWordsValues.prefix(1) } ?? [],
            fingerprint: embedding?.modelFingerprint, model: embedding?.modelID)
        let mandatory = Set(generation.atoms.lazy.filter {
            derived.protectedAgreementAtomIDs.contains($0.draft.id) && ($0.draft.kind == .correction
                || !request.suppressedAtomIDs.contains($0.draft.id) && !derived.precoveredSourceIDs.contains($0.draft.sourceID))
                && ContextCorrectionScope.protects($0.draft, in: scope)
        }.map(\.draft.id))
        func makeNeed(_ characterBudget: Int) -> NeedSignal {
            NeedSignal(
                message: request.userMessage, recallSubject: request.recallSubject, surface: request.surface, origin: request.origin,
                authorization: ContextSelectionAuthorization(allowedOrigins: [request.origin],
                    allowedPrivacy: request.allowedPrivacy, allowedSourceIDs: derived.allowedSourceIDs,
                    permissionLabels: request.permissionLabels),
                sessionID: request.sessionID, recentTurns: request.recentTurns, activeTask: request.activeTask,
                unresolvedQuestion: request.unresolvedQuestion, goal: request.goal, cognitiveActivation: activation,
                feedbackUtilityOverrides: utility, feedbackDecayOverrides: decay, memoryReachability: reachability,
                servedTurnsAgo: servedTurnsAgo, precoveredSourceIDs: derived.precoveredSourceIDs,
                mandatoryAtomIDs: mandatory, deletedAtomIDs: request.suppressedAtomIDs.subtracting(mandatory),
                queryEmbedding: request.queryEmbedding?.values, alternateQueryEmbedding: request.queryEmbedding?.alternateValues,
                ownWordsQueryEmbeddings: request.queryEmbedding?.ownWordsValues,
                participantNames: request.queryEmbedding?.participants ?? [],
                queryEmbeddingModelFingerprint: request.queryEmbedding?.modelFingerprint,
                queryEmbeddingModelID: request.queryEmbedding?.modelID, availableGenerationID: generation.generation.id,
                characterBudget: characterBudget, packetAtomExpandThresholdChars: request.packetAtomExpandThresholdChars,
                memoryAtomRowLimit: request.memoryAtomRowLimit, now: Date(), cacheState: cacheState)
        }
        let need = makeNeed(request.characterBudget)
        do {
            let selection = try selector.selectForTurn(need, from: generation, pinnedTo: snapshot, sourceReadFailures: readFailures)
            return (selection.packet, selection.seeds, selection.rowLimit, need, nil)
        } catch ContextSelectionError.mandatoryBudgetExceeded(let required, _)
            where request.maximumCharacterBudget > request.characterBudget
        {
            let expanded = min(request.maximumCharacterBudget,
                max(request.characterBudget, required + request.postMandatoryCharacterReserve))
            guard expanded >= required else {
                throw ContextSelectionError.mandatoryBudgetExceeded(required: required, limit: request.maximumCharacterBudget)
            }
            let expandedNeed = makeNeed(expanded)
            let selection = try selector.selectForTurn(expandedNeed, from: generation, pinnedTo: snapshot, sourceReadFailures: readFailures)
            return (selection.packet, selection.seeds, selection.rowLimit, expandedNeed, ContextFlowBudgetExpansion(
                requestedCharacterBudget: request.characterBudget, effectiveCharacterBudget: expanded,
                maximumCharacterBudget: request.maximumCharacterBudget, mandatoryCharacterBudget: required,
                grantedPostMandatoryReserve: max(0, expanded - required)))
        }
    }

    private static func verifier(
        _ providers: [any ContextCompiledProjectionProvider], generation: ContextStoredGeneration, surface: ContextSurface
    ) -> @Sendable ([ContextStoredAtom]) async -> ContextTurnExclusion {
        { chosen in
            var exclusion = ContextTurnExclusion()
            for provider in providers {
                let check = await provider.verify(chosen, in: generation, surface: surface)
                exclusion.atomIDs.formUnion(check.atomIDs)
                exclusion.unverified += check.unverified
            }
            return exclusion
        }
    }

    @concurrent private static func verified(
        _ packet: ContextPacket, by verifier: @Sendable ([ContextStoredAtom]) async -> ContextTurnExclusion,
        in generation: ContextStoredGeneration, seeds: [ContextAtomID]
    ) async -> ContextPacket {
        let chosenIDs = Set(packet.selectedItems.map(\.pointer.atomID) + packet.expandablePointers.map(\.atomID))
        let found: [ContextStoredAtom] = chosenIDs.flatMap { generation.atoms(id: $0) }
        let chosen = found.sorted { (a: ContextStoredAtom, b: ContextStoredAtom) -> Bool in
            if a.draft.sourceID != b.draft.sourceID { return a.draft.sourceID < b.draft.sourceID }
            return a.draft.id < b.draft.id
        }
        let check = await verifier(chosen)
        return withholding(check, from: packet, seeds: seeds)
    }

    private static func withholding(_ check: ContextTurnExclusion, from packet: ContextPacket, seeds: [ContextAtomID] = []) -> ContextPacket {
        guard !check.atomIDs.isEmpty || !check.unverified.isEmpty else { return packet }
        var withheld = check.atomIDs
        if !check.atomIDs.isDisjoint(with: seeds) {
            withheld.formUnion(packet.associationPointers.map(\.atomID))
        }
        let removed = packet.selectedItems.filter { check.atomIDs.contains($0.pointer.atomID) }
        let budget = ContextBudgetUsage(characterLimit: packet.budget.characterLimit,
            usedCharacters: packet.budget.usedCharacters - removed.reduce(0) { $0 + $1.characterCount },
            mandatoryCharacters: packet.budget.mandatoryCharacters - removed.filter(\.mandatory).reduce(0) { $0 + $1.characterCount })
        return ContextPacket(
            generationID: packet.generationID, sourceFingerprint: packet.sourceFingerprint,
            selectedItems: packet.selectedItems.filter { !check.atomIDs.contains($0.pointer.atomID) },
            expandablePointers: packet.expandablePointers.filter { !withheld.contains($0.atomID) },
            degradedSources: packet.degradedSources + check.unverified,
            budget: budget, receipt: packet.receipt, associationWalkMicroseconds: packet.associationWalkMicroseconds)
    }

}
