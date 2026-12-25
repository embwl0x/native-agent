import Foundation
import HashTreeCollections
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
import DeskCore
import CryptoKit
import GRDB
// Blueprint: | `ContextPreparation+SourceReconciliation.swift` | source compilation, checked faults and gated generation publication; a change that comes while the published generation is reopened waits for it |

extension ContextPreparation {
    private struct ReconciliationBatch: Sendable {
        let requestID: UInt64
        let reason: String
        let compiledProjectionIdentifiers: Set<String>
        let touchedMemoryIDs: [String: Set<String>]
    }

    private struct ReconciliationCandidate: Sendable {
        let batch: ReconciliationBatch
        let baselineGenerationID: Int64?
        let changedSources: [ContextSourceID: ContextCompiledSource]
        let removedSourceIDs: Set<ContextSourceID>
        let successfulSources: [ContextSourceID: ContextCompiledSource]
        let compileFailures: [ContextSourceID: String]
        let checkedSourceIDs: [String: Set<ContextSourceID>]
        let projectionReadResults: [String: [ContextSourceID: String]]
        let madeFrom: [String: String?]
    }

    public func sourceDidChange(_ changes: [DerivedSourceChange]) async {
        _ = await reconcileSourceChanges(changes)
    }

    public func reconcileSourceChanges(_ changes: [DerivedSourceChange]) async -> Bool {
        guard !reconciliationClosed, mode != .off, !changes.isEmpty, !Task.isCancelled else { return false }
        let lifecycleID = self.lifecycleID
        let semanticChanges = changes.filter(\.semantic)
        let invalidatedProjectionIDs = Set(compiledProjectionProviders.compactMap { provider in
            semanticChanges.contains(where: provider.isInvalidated)
                ? provider.projectionIdentifier
                : nil
        })
        let mirrorNamespaces = mirrorProvider.invalidationNamespaces
        let projectionNamespaces = Set(compiledProjectionProviders.flatMap(\.invalidationNamespaces)).subtracting(mirrorNamespaces)
        let registrationChanges = semanticChanges.filter {
            !projectionNamespaces.contains($0.namespace)
        }
        if registrationChanges.isEmpty {
            guard !invalidatedProjectionIDs.isEmpty else { return true }
            return await reconcile(reason: "compiled_projection_invalidation",
                compiledProjectionIdentifiers: invalidatedProjectionIDs, changes: semanticChanges)
        }
        guard await refreshDiscoveredSources() else {
            if isCurrent(lifecycleID), !invalidatedProjectionIDs.isEmpty {
                await reconcile(reason: "compiled_projection_invalidation",
                    compiledProjectionIdentifiers: invalidatedProjectionIDs, changes: semanticChanges)
            }
            return false
        }
        guard isCurrent(lifecycleID), let ids = mirrorSources?.sourceIDs else { return false }
        var refreshMirrors = false
        var full = false
        for change in registrationChanges {
            if change.operation == .reconcile {
                full = true
                break
            }
            if mirrorNamespaces.contains(change.namespace) || ids.contains(ContextSourceID(rawValue: change.stableID)) {
                refreshMirrors = true
            } else if change.canonicalLocator == nil {
                full = true
                break
            }
        }
        let completed = await reconcile(refreshMirrors: full || refreshMirrors, reason: "direct_invalidation",
            compiledProjectionIdentifiers: full ? allProjectionIDs : invalidatedProjectionIDs,
            changes: full ? [] : semanticChanges)
        return completed && isCurrent(lifecycleID)
    }

    private func activateStoredGeneration(_ stored: ContextStoredGeneration) {
        if let activeStoredGeneration,
           activeStoredGeneration.generation.id != stored.generation.id
                || activeStoredGeneration.generation.sourceFingerprint
                    != stored.generation.sourceFingerprint {
            invalidateGenerationDerivedCache()
        }
        activeStoredGeneration = stored
    }

    private var allProjectionIDs: Set<String> { Set(compiledProjectionProviders.map(\.projectionIdentifier)) }

    @discardableResult
    func reconcileAll(reason: String) async -> Bool {
        guard await refreshDiscoveredSources() else { return false }
        return await reconcile(refreshMirrors: true, reason: reason, compiledProjectionIdentifiers: allProjectionIDs)
    }

    @discardableResult
    private func reconcile(
        refreshMirrors: Bool = false,
        reason: String,
        compiledProjectionIdentifiers: Set<String>, changes: [DerivedSourceChange] = []
    ) async -> Bool {
        while let opening, !reconciliationClosed, !Task.isCancelled { await opening.park() }
        guard !reconciliationClosed, mode != .off, !Task.isCancelled else { return false }
        nextReconciliationRequestID &+= 1
        let requestID = nextReconciliationRequestID
        if refreshMirrors { pendingMirrorRequestID = requestID }
        for provider in compiledProjectionProviders where compiledProjectionIdentifiers.contains(provider.projectionIdentifier) {
            let identifier = provider.projectionIdentifier
            let invalidations = changes.filter(provider.isInvalidated)
            if !invalidations.isEmpty, invalidations.allSatisfy({ $0.touchedMemoryIDs != nil }),
               pendingProjectionReconciliationRequestIDs[identifier] == nil || pendingMemoryIDs[identifier] != nil {
                pendingMemoryIDs[identifier, default: []].formUnion(invalidations.flatMap { $0.touchedMemoryIDs ?? [] })
            } else {
                pendingMemoryIDs.removeValue(forKey: identifier)
            }
            pendingProjectionReconciliationRequestIDs[identifier] = requestID
        }
        while compileInProgress, !reconciliationClosed, !Task.isCancelled {
            let done = compileDone
            await done.park()
        }
        guard !reconciliationClosed, requestID == nextReconciliationRequestID, !Task.isCancelled else { return false }
        if pendingMirrorRequestID == nil, pendingProjectionReconciliationRequestIDs.isEmpty {
            return activeStoredGeneration != nil
        }
        let batch = ReconciliationBatch(
            requestID: requestID,
            reason: reason,
            compiledProjectionIdentifiers: Set(pendingProjectionReconciliationRequestIDs.keys),
            touchedMemoryIDs: pendingMemoryIDs
        )

        var compileFailures: [ContextSourceID: String] = [:]
        compileInProgress = true
        let candidate: ReconciliationCandidate
        do {
            candidate = try await makeCandidate(for: batch, compileFailures: &compileFailures, stopWhenSuperseded: true)
            finishCompile()
        } catch is CancellationError {
            finishCompile()
            return false
        } catch {
            finishCompile()
            await commitFailure(error, compileFailures: compileFailures, for: batch)
            return false
        }
        return await commit(candidate)
    }

    private func checkCandidateAdmission(_ requestID: UInt64, enabled: Bool) throws {
        if enabled, reconciliationClosed || Task.isCancelled || requestID != nextReconciliationRequestID {
            throw CancellationError()
        }
    }

    private func makeCandidate(
        for batch: ReconciliationBatch,
        compileFailures: inout [ContextSourceID: String],
        stopWhenSuperseded: Bool = false
    ) async throws -> ReconciliationCandidate {
        try checkCandidateAdmission(batch.requestID, enabled: stopWhenSuperseded)
        let durableGeneration = try await store.activeGeneration()
        try checkCandidateAdmission(batch.requestID, enabled: stopWhenSuperseded)
        let active: ContextStoredGeneration?
        if let retained = activeStoredGeneration, retained.generation.id == durableGeneration?.id {
            active = retained
        } else {
            if let durableGeneration {
                active = try await store.loadGeneration(id: durableGeneration.id)
                try checkCandidateAdmission(batch.requestID, enabled: stopWhenSuperseded)
            } else {
                active = nil
            }
        }
        var previousBySource = active?.compiledSources ?? ContextCompiledSources()
        previousBySource.owed = try await store.degradedSourceIDs()
        try checkCandidateAdmission(batch.requestID, enabled: stopWhenSuperseded)
        var changedSources: [ContextSourceID: ContextCompiledSource] = [:]
        var removedSourceIDs = Set<ContextSourceID>()
        if let ids = mirrorSources?.sourceIDs {
            removedSourceIDs.formUnion(previousBySource.ids(owner: ContextPersonaSourceNaming.owner).filter { !ids.contains($0) })
            removedSourceIDs.formUnion(previousBySource.ids(owner: "nativeagent.markdown.skill-bodies"))
        }
        var successfulSources: [ContextSourceID: ContextCompiledSource] = [:]
        let projectionIdentifiers = active?.generation.id != activeStoredGeneration?.generation.id
            ? allProjectionIDs : batch.compiledProjectionIdentifiers
        var checkedSourceIDs: [String: Set<ContextSourceID>] = [:]
        var projectionReadResults: [String: [ContextSourceID: String]] = [:]
        var madeFrom: [String: String?] = [:]
        if !projectionIdentifiers.isEmpty {
            for provider in compiledProjectionProviders where
                projectionIdentifiers.contains(provider.projectionIdentifier) {
                try checkCandidateAdmission(batch.requestID, enabled: stopWhenSuperseded)
                let failedLast = provider.readsAllAfterFailure && sourceReadFailures[provider.projectionIdentifier] != nil
                let touched = active != nil && active?.generation.id == activeStoredGeneration?.generation.id && !failedLast
                    ? batch.touchedMemoryIDs[provider.projectionIdentifier] : nil
                let result = try await provider.compiledProjection(previousSources: previousBySource, touchedMemoryIDs: touched)
                checkedSourceIDs[provider.projectionIdentifier] = result.checkedSourceIDs
                if result.madeFrom != previousBySource.madeFrom[provider.projectionIdentifier] {
                    madeFrom.updateValue(result.madeFrom, forKey: provider.projectionIdentifier)
                }
                try checkCandidateAdmission(batch.requestID, enabled: stopWhenSuperseded)
                for source in result.verifiedSources { successfulSources[source.descriptor.id] = source }
                var failures: [ContextSourceID: String] = [:]
                for (id, reason) in result.sourceFailures {
                    let safeReason = String(ContextSecretContentPolicy.redactedFragment(reason).prefix(2_048))
                    failures[id] = safeReason
                    compileFailures[id] = safeReason
                }
                projectionReadResults[provider.projectionIdentifier] = failures
                for source in result.changedSources {
                    if changedSources.updateValue(source, forKey: source.descriptor.id) != nil {
                        throw ContextFlowCoordinatorError.duplicateProjectedSource(source.descriptor.id)
                    }
                }
                removedSourceIDs.formUnion(result.removedSourceIDs)
            }
        }

        return ReconciliationCandidate(
            batch: batch,
            baselineGenerationID: active?.generation.id,
            changedSources: changedSources,
            removedSourceIDs: removedSourceIDs,
            successfulSources: successfulSources,
            compileFailures: compileFailures,
            checkedSourceIDs: checkedSourceIDs, projectionReadResults: projectionReadResults, madeFrom: madeFrom
        )
    }

    private func commit(_ candidate: ReconciliationCandidate) async -> Bool {
        guard await beginPublication(for: candidate.batch.requestID) else { return false }
        defer { finishPublication() }

        do {
            var candidate = candidate
            if try await store.activeGeneration()?.id != candidate.baselineGenerationID {
                var compileFailures: [ContextSourceID: String] = [:]
                candidate = try await makeCandidate(for: candidate.batch, compileFailures: &compileFailures)
            }
            var admittedReadFailures = sourceReadFailures
            for (id, failures) in candidate.projectionReadResults {
                var remaining = admittedReadFailures[id] ?? [:]
                if let checked = candidate.checkedSourceIDs[id] {
                    for source in checked { remaining.removeValue(forKey: source) }
                    remaining.merge(failures) { _, new in new }
                } else {
                    remaining = failures
                }
                admittedReadFailures[id] = remaining.isEmpty ? nil : remaining
            }
            let degradedSourceIDs = try await store.degradedSourceIDs()
            let sameDegradedCount = degradedSourceIDs.count == activeStoredGeneration?.degradedCount
            for (sourceID, error) in candidate.compileFailures.sorted(by: { $0.key < $1.key }) {
                try await markSourceDegraded(sourceID, error: error)
            }
            var changedBySource = candidate.changedSources
            let recoveredSourceIDs = degradedSourceIDs
                .intersection(candidate.successfulSources.keys)
                .subtracting(candidate.compileFailures.keys)
            for sourceID in recoveredSourceIDs {
                if let source = candidate.successfulSources[sourceID] {
                    changedBySource[sourceID] = source
                }
            }

            let sourcesChanged = !changedBySource.isEmpty || !candidate.removedSourceIDs.isEmpty || candidate.baselineGenerationID == nil
            let checkedTopology = ["nativeagent.memory-v2", "nativeagent.knowledge-graph", "nativeagent.studio"].contains {
                candidate.projectionReadResults[$0] != nil
            }
            var checkedGraph: Result<ContextAssociationGraph, any Error>?
            if checkedTopology, !sourcesChanged, let retained = activeStoredGeneration, retained.generation.id == candidate.baselineGenerationID {
                checkedGraph = try await readAssociationGraph(in: retained)
            }
            let topologyChanged: Bool
            switch (checkedGraph, associationGraph) {
            case (.success(let checked)?, .success(let previous)?):
                topologyChanged = checked.edges != previous.edges
            case (.success(_)?, _):
                topologyChanged = true
            default:
                topologyChanged = false
            }
            var publication: ContextGenerationRecord?
            if sourcesChanged || topologyChanged {
                publication = try await store.publish(ContextGenerationDraft(
                    reason: candidate.batch.reason,
                    changedSources: changedBySource.values.sorted {
                        $0.descriptor.id < $1.descriptor.id
                    },
                    removedSourceIDs: candidate.removedSourceIDs
                ), associationTopologyChanged: topologyChanged, madeFrom: candidate.madeFrom)
            } else if !candidate.madeFrom.isEmpty {
                try await store.keep(madeFrom: candidate.madeFrom)
            }

            let stored: ContextStoredGeneration
            var patch: GenerationPatch?
            let durable = try await store.activeGeneration()
            if var retained = activeStoredGeneration, sameDegradedCount,
               let durable, let publication, publication.id == durable.id,
               publication.parentID == retained.generation.id {
                let replaced = candidate.removedSourceIDs.union(changedBySource.keys)
                let rows = try await store.publishedRows(generation: durable.id, sourceIDs: Array(changedBySource.keys))
                let removed = retained.apply(durable, sources: rows.sources, atoms: rows.atoms, replaced: replaced)
                retained.keep(madeFrom: candidate.madeFrom)
                patch = GenerationPatch(replaced: replaced, removed: removed, changed: rows.atoms)
                stored = retained
            } else if var retained = activeStoredGeneration, sameDegradedCount, durable?.id == retained.generation.id {
                retained.keep(madeFrom: candidate.madeFrom)
                patch = GenerationPatch(replaced: [], removed: [], changed: [])
                stored = retained
            } else {
                guard let loaded = try await store.loadActiveGeneration() else {
                    throw ContextFlowCoordinatorError.activeGenerationUnavailable
                }
                stored = loaded
            }
            try await activate(stored, requestID: candidate.batch.requestID, readFailures: admittedReadFailures, patch: patch,
                               refreshGraph: checkedTopology, checkedGraph: checkedGraph)
            lastReconciledAt = Date()
            acknowledge(candidate.batch)
            await pruneStoreIfDue()
            return !Task.isCancelled
        } catch is CancellationError {
            return false
        } catch {
            recordReconciliationFailure(error)
            return false
        }
    }

    struct GenerationPatch {
        let replaced: Set<ContextSourceID>
        let removed: Set<ContextAtomID>
        let changed: [ContextStoredAtom]
    }

    private func readAssociationGraph(in generation: ContextStoredGeneration) async throws -> Result<ContextAssociationGraph, any Error>? {
        guard let provider = compiledProjectionProviders.compactMap({ $0 as? any ContextAssociationProjecting }).first else { return nil }
        do { return .success(try await provider.associationGraph(in: generation)) }
        catch is CancellationError { throw CancellationError() }
        catch { return .failure(error) }
    }

    func activate(_ stored: ContextStoredGeneration, requestID: UInt64,
                  readFailures: [String: [ContextSourceID: String]]? = nil, patch: GenerationPatch? = nil,
                  refreshGraph: Bool = true, checkedGraph: Result<ContextAssociationGraph, any Error>? = nil) async throws {
        var graph = checkedGraph ?? associationGraph
        if checkedGraph == nil, graph == nil || refreshGraph || patch == nil { graph = try await readAssociationGraph(in: stored) }
        if mirrorSources == nil { try await readMirrorSources() }
        guard let mirrors = mirrorSources?.mirrors else { throw CancellationError() }
        guard !reconciliationClosed, requestID == nextReconciliationRequestID, !Task.isCancelled else { throw CancellationError() }
        let currentSnapshot = arena.currentSnapshot()
        let snapshot: ContextGenerationSnapshot
        if let currentSnapshot,
           currentSnapshot.generationID == stored.generation.id,
           currentSnapshot.sourceFingerprint == stored.generation.sourceFingerprint,
           currentSnapshot.requiredDocumentMirrors == mirrors.sorted(by: { $0.personaID < $1.personaID }),
           currentSnapshot.table.count == stored.generation.atomCount {
            snapshot = currentSnapshot
        } else if let currentSnapshot, let patch,
                  currentSnapshot.generationID == stored.generation.parentID || currentSnapshot.generationID == stored.generation.id {
            snapshot = try currentSnapshot.patching(generation: stored.generation, mirrors: mirrors,
                removedAtomIDs: patch.removed, changedAtoms: patch.changed)
        } else {
            snapshot = try Self.makeArenaSnapshot(stored: stored, mirrors: mirrors)
        }
        let outcome: ContextArenaPublicationOutcome?
        if currentSnapshot == snapshot {
            outcome = nil
        } else if currentSnapshot?.generationID == stored.generation.id {
            outcome = arena.rehydrate(snapshot)
        } else {
            outcome = arena.publish(snapshot)
        }
        switch outcome {
        case nil, .published, .rehydrated:
            lastError = nil
            let previous = activeStoredGeneration
            associationGraph = graph
            activateStoredGeneration(stored)
            if let readFailures { sourceReadFailures = readFailures }
            for provider in compiledProjectionProviders {
                provider.didPublish(generation: stored, replacedSourceIDs: patch?.replaced, previous: previous)
            }
        case .retainedLastGood(let failure, _):
            throw ContextFlowCoordinatorError.arenaPublicationFailed(String(describing: failure))
        }
    }

    private func pruneStoreIfDue(now: Date = Date()) async {
        if let lastPruneAt, now.timeIntervalSince(lastPruneAt) < pruneInterval { return }
        do {
            let result = try await store.prune()
            lastPruneAt = now
            let vacuumDue = lastVacuumAt.map { now.timeIntervalSince($0) >= vacuumInterval } ?? true
            if vacuumDue && result.totalDeleted > 0 {
                do {
                    try await store.vacuum()
                    lastVacuumAt = now
                } catch {
                    lastError = "context store vacuum failed; retried in the next due window: \(error)"
                    diagnostics("[context-flow] \(lastError ?? "")")
                }
            }
        } catch {
            lastError = "context store prune failed; retried at the next due commit: \(error)"
            diagnostics("[context-flow] \(lastError ?? "")")
        }
    }

    private func commitFailure(
        _ error: any Error,
        compileFailures: [ContextSourceID: String],
        for batch: ReconciliationBatch
    ) async {
        guard await beginPublication(for: batch.requestID) else { return }
        defer { finishPublication() }
        for (sourceID, compileError) in compileFailures.sorted(by: { $0.key < $1.key }) {
            do { try await markSourceDegraded(sourceID, error: compileError) }
            catch { recordReconciliationFailure(error); return }
        }
        recordReconciliationFailure(error)
    }

    private func markSourceDegraded(_ sourceID: ContextSourceID, error: String) async throws {
        try await store.markSourceDegraded(sourceID, error: error)
        arena.healthEvents.signal()
        invalidateGenerationDerivedCache()
        activeStoredGeneration?.markDegraded(sourceID, error: error)
    }

    private func acknowledge(_ batch: ReconciliationBatch) {
        if let pending = pendingMirrorRequestID, pending <= batch.requestID { pendingMirrorRequestID = nil }
        pendingProjectionReconciliationRequestIDs = pendingProjectionReconciliationRequestIDs.filter { $0.value > batch.requestID }
        pendingMemoryIDs = pendingMemoryIDs.filter { pendingProjectionReconciliationRequestIDs[$0.key] != nil }
    }

    private func recordReconciliationFailure(_ error: any Error) {
        lastError = String(describing: error)
        nextReconciliationRequestID &+= 1
    }

    private func readMirrorSources() async throws {
        let ticket = mirrorReads.begin()
        defer { mirrorReads.retire(ticket) }
        let read = try await mirrorProvider.contextSources()
        mirrorReads.publish(ticket) {
            let previous = mirrorSources?.sourceIDs.count ?? 0
            mirrorSources = read
            if previous != read.sourceIDs.count { arena.healthEvents.signal() }
        }
    }

    private func refreshDiscoveredSources() async -> Bool {
        let lifecycleID = self.lifecycleID
        guard isCurrent(lifecycleID) else { return false }
        do {
            try await readMirrorSources()
            return isCurrent(lifecycleID)
        } catch is CancellationError {
            return false
        } catch {
            guard isCurrent(lifecycleID) else { return false }
            recordReconciliationFailure(error)
            return false
        }
    }

    private static func makeArenaSnapshot(
        stored: ContextStoredGeneration,
        mirrors: [RequiredDocumentMirror]
    ) throws -> ContextGenerationSnapshot {
        try ContextGenerationSnapshot(
            generationID: stored.generation.id,
            sourceFingerprint: stored.generation.sourceFingerprint,
            requiredDocumentMirrors: mirrors,
            atoms: stored.atoms
        )
    }
}
