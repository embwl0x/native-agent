import Foundation
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
import DeskCore
import CryptoKit
import GRDB
import SenseCore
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
        let carriedMemoryIDs: Set<String>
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
            carriedMemoryIDs = request.carriedMemoryIDs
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
        table: ContextMindTable,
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
        let personaSources = Set(mirror.documents.compactMap(\.sourceID))
        let memoryPersonaPrefix = ContextPersonaSourceNaming.scopedMemoryLocatorPrefix(for: mirror.personaID.rawValue)
        var allowedSourceIDs = Set<ContextSourceID>()
        var precoveredSourceIDs = Set<ContextSourceID>()
        allowedSourceIDs.reserveCapacity(generation.sources.count)
        var slotScopedMemorySourceCount = 0
        for source in generation.sources {
            try Task.checkCancellation()
            if excludedSourceOwners.contains(source.descriptor.owner) { continue }
            if !request.memoryRecallEnabled,
               ["nativeagent.memory-v2", "nativeagent.knowledge-graph"].contains(source.descriptor.owner) { continue }
            if !request.livedRecallEnabled, source.descriptor.owner == "nativeagent.lived-moments" { continue }
            var covered = source.descriptor.owner == ContextPersonaSourceNaming.owner
            if source.descriptor.owner == "nativeagent.memory-v2",
               let record = ContextPersonaSourceNaming.memoryRecord(in: source.descriptor.canonicalLocator) {
                if let memoryPersonaPrefix, record.prefix == memoryPersonaPrefix[...] { slotScopedMemorySourceCount += 1 }
                covered = !request.carriedMemoryIDs.isEmpty && request.carriedMemoryIDs.contains(String(record.id))
            }
            let id = source.descriptor.id
            guard source.descriptor.permittedSurfaces.contains(request.surface),
                  request.allowedPrivacy.contains(source.descriptor.privacy),
                  source.descriptor.owner != ContextPersonaSourceNaming.owner
                    || source.descriptor.canonicalLocator.hasPrefix(personaPrefix) && (personaSources.contains(id)
                        || source.descriptor.canonicalLocator.hasPrefix(personaPrefix + "surfaces/")) else { continue }
            allowedSourceIDs.insert(id)
            if covered { precoveredSourceIDs.insert(id) }
        }

        let protectedAgreementAtomIDs = Set(table.order.lazy.map { table[$0] }.filter { facts in
            let atom = facts.atom
            return facts.occasion.isStandingAgreement && facts.occasion.hasTopics
                && atom.validToGeneration == nil
                && allowedSourceIDs.contains(atom.draft.sourceID)
                && request.allowedPrivacy.contains(atom.draft.privacy)
                && atom.draft.permittedSurfaces.contains(request.surface)
        }.map(\.atom.draft.id))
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

    package func standReady(_ request: ContextTurnRequest) {
        guard started, mode == .active, let generation = activeStoredGeneration, let snapshot = arena.currentSnapshot() else { return }
        _ = try? generationInputs(request, generation: generation, snapshot: snapshot)
        _ = try? feedbackReading(for: generation)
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
        if !ReplyInfluence.voice.enabled() {
            let documents = mirror.documents.filter { !ReplyInfluence.expressive.contains(String($0.id.rawValue.dropLast(3))) }
            let fingerprint = ContextStableID.digest(parts: documents.flatMap { [$0.id.rawValue, $0.sourceHash] })
            let key = try StablePromptKernelKey(personaID: mirror.personaID, surfaceVariant: surface, sourceFingerprint: fingerprint)
            let plain = try StablePromptKernel(key: key, includedDocumentIDs: [RequiredDocumentID(rawValue: "AGENTS.md")],
                requestedPersonaOverride: kernel.requestedPersonaOverride, surfaceGuidance: kernel.surfaceGuidance)
            let filtered = try RequiredDocumentMirror(personaID: mirror.personaID, sourceFingerprint: fingerprint, documents: documents, kernels: [plain])
            return (filtered, plain, try generationDerivedTurnState(generation: generation, table: snapshot.table, request: request,
                                                                   mirror: filtered, kernel: plain))
        }
        return (mirror, kernel, try generationDerivedTurnState(generation: generation, table: snapshot.table, request: request,
                                                                  mirror: mirror, kernel: kernel))
    }

    package typealias AssociationReader = @Sendable ([String: ContextAtomID], ContextStoredGeneration, NeedSignal) async throws -> (verified: Set<ContextAtomID>, studioAllowed: Bool)

    private func associate(_ direct: ContextPacket, seeds: [ContextAtomID], places: ContextSelector.Places, need: NeedSignal, generation: ContextStoredGeneration,
                           graph: Result<ContextAssociationGraph, any Error>?, reader: AssociationReader?) async throws -> ContextPacket {
        guard let reader, let graph, !seeds.isEmpty, selector.hasAssociationRoom(in: direct, places: places) else { return direct }
        do {
            let graph = try graph.get()
            guard !graph.edges.isEmpty else { return direct }
            let eligible = Set(direct.receipt.eligibility.filter(\.eligible).map(\.atomID))
            let (verified, studioAllowed) = try await reader(graph.records.filter { eligible.contains($0.value) }, generation, need)
            try Task.checkCancellation()
            return selector.addingAssociations(to: direct, seeds: seeds, places: places, graph: graph, verified: verified, studioAllowed: studioAllowed,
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
            let taught = try feedbackReading(for: generation), graph = associationGraph
            let selection = try await Self.selectTurnPacket(
                selector: selector, request: request, generation: generation, snapshot: lease.snapshot,
                derived: generationDerived, cacheState: cacheState, readFailures: readFailures, taught: taught)
            let verifier = Self.verifier(compiledProjectionProviders, generation: generation, surface: request.surface)
            let associated = try await associate(selection.packet, seeds: selection.seeds, places: selection.places, need: selection.need, generation: generation,
                                                 graph: graph, reader: associationReader)
            let packet = await Self.verified(associated, by: verifier, in: generation, seeds: selection.seeds)
            let recordsFeedback = !Self.isTestSession(request.sessionID)
            let feedbackHandler: (@Sendable (
                ContextFeedbackSignal,
                [ContextAtomID],
                [String]
            ) async -> Void)?
            if recordsFeedback {
                feedbackHandler = { [weak self] signal, atomIDs, evidenceIDs in
                    await self?.recordFeedback(
                        signal: signal,
                        atomIDs: atomIDs,
                        evidenceIDs: evidenceIDs,
                        generationID: generation.generation.id
                    )
                }
            } else {
                feedbackHandler = nil
            }
            let providers = compiledProjectionProviders
            let deliveryHandler: @Sendable ([ContextPacketItem]) async -> Void = { items in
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

    @concurrent private static func selectTurnPacket(
        selector: ContextSelector, request: ContextTurnRequest, generation: ContextStoredGeneration,
        snapshot: ContextGenerationSnapshot, derived: GenerationDerivedTurnState, cacheState: ContextSelectionCacheState,
        readFailures: [ContextDegradedSourceNotice], taught: ContextFeedbackState.Reading
    ) async throws -> (packet: ContextPacket, seeds: [ContextAtomID], places: ContextSelector.Places, need: NeedSignal, expansion: ContextFlowBudgetExpansion?) {
        let embedding = request.queryEmbedding
        let scope = ContextCorrectionScope.TurnScope(message: request.userMessage,
            plainReadings: embedding?.readings.message ?? [],
            fingerprint: embedding?.modelFingerprint, model: embedding?.modelID)
        let (suppressed, activation) = request.attention(in: generation, learned: taught.activation)
        let mandatory = derived.protectedAgreementAtomIDs.filter { id in
            snapshot.table.row(of: id).map { snapshot.table[$0] }.map {
                ($0.atom.draft.kind == .correction
                    || !suppressed.contains(id) && !derived.precoveredSourceIDs.contains($0.atom.draft.sourceID))
                    && $0.occasion.protects(in: scope)
            } == true
        }
        func makeNeed(_ characterBudget: Int) -> NeedSignal {
            NeedSignal(
                message: request.userMessage, recallSubject: request.recallSubject, surface: request.surface, origin: request.origin,
                authorization: ContextSelectionAuthorization(allowedOrigins: [request.origin],
                    allowedPrivacy: request.allowedPrivacy, allowedSourceIDs: derived.allowedSourceIDs,
                    permissionLabels: request.permissionLabels),
                sessionID: request.sessionID, wordRarity: request.wordRarity, activeTask: request.activeTask,
                unresolvedQuestion: request.unresolvedQuestion, goal: request.goal, cognitiveActivation: activation,
                feedbackUtilityOverrides: taught.utility, feedbackDecayOverrides: taught.decay, memoryReachability: taught.reachability,
                servedAhead: Dictionary(uniqueKeysWithValues: request.served.ahead.map { (ContextAtomID(rawValue: $0.key), $0.value) }),
                passedReadings: request.served.passed, precoveredSourceIDs: derived.precoveredSourceIDs,
                mandatoryAtomIDs: mandatory, deletedAtomIDs: suppressed.subtracting(mandatory),
                queryReadings: request.queryEmbedding?.readings,
                participantNames: request.queryEmbedding?.participants ?? [],
                queryEmbeddingModelFingerprint: request.queryEmbedding?.modelFingerprint,
                queryEmbeddingModelID: request.queryEmbedding?.modelID, availableGenerationID: generation.generation.id,
                characterBudget: characterBudget, packetAtomExpandThresholdChars: request.packetAtomExpandThresholdChars,
                memoryAtomRowLimit: request.memoryAtomRowLimit, now: Date(), cacheState: cacheState)
        }
        let need = makeNeed(request.characterBudget)
        do {
            let selection = try selector.selectForTurn(need, from: generation, pinnedTo: snapshot, sourceReadFailures: readFailures)
            return (selection.packet, selection.seeds, selection.places, need, nil)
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
            return (selection.packet, selection.seeds, selection.places, expandedNeed, ContextFlowBudgetExpansion(
                requestedCharacterBudget: request.characterBudget, effectiveCharacterBudget: expanded,
                maximumCharacterBudget: request.maximumCharacterBudget, mandatoryCharacterBudget: required,
                grantedPostMandatoryReserve: max(0, expanded - required)))
        }
    }

    static func verifier(
        _ providers: [any ContextCompiledProjectionProvider], generation: ContextStoredGeneration, surface: ContextSurface
    ) -> @Sendable ([ContextStoredAtom]) async -> ContextTurnExclusion {
        { chosen in
            await withTaskGroup(of: (Int, ContextTurnExclusion).self) { group in
                for (index, provider) in providers.enumerated() {
                    group.addTask { (index, await provider.verify(chosen, in: generation, surface: surface)) }
                }
                var checks: [Int: ContextTurnExclusion] = [:]
                for await (index, check) in group { checks[index] = check }
                return providers.indices.reduce(into: ContextTurnExclusion()) { exclusion, index in
                    guard let check = checks[index] else { return }
                    exclusion.atomIDs.formUnion(check.atomIDs)
                    exclusion.unverified += check.unverified
                }
            }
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
        let kept = ContextPacket.survivors(packet.selectedItems, excluding: check.atomIDs)
        let associations = packet.associationPointers.filter { !withheld.contains($0.atomID) }
        let pointerCost = associations.enumerated().reduce(0) {
            $0 + ContextPacket.associationCost($1.element, first: $1.offset == 0)
        }
        let budget = ContextBudgetUsage(characterLimit: packet.budget.characterLimit,
            usedCharacters: kept.reduce(pointerCost) { $0 + $1.characterCount },
            mandatoryCharacters: kept.filter(\.mandatory).reduce(0) { $0 + $1.characterCount })
        return ContextPacket(
            generationID: packet.generationID, sourceFingerprint: packet.sourceFingerprint,
            selectedItems: kept,
            expandablePointers: packet.expandablePointers.filter { !withheld.contains($0.atomID) },
            degradedSources: packet.degradedSources + check.unverified,
            budget: budget, receipt: packet.receipt, associationWalkMicroseconds: packet.associationWalkMicroseconds)
    }

}
