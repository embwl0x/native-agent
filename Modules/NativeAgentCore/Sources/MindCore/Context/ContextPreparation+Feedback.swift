import Foundation
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
import DeskCore
import CryptoKit
import GRDB
// Blueprint: | `ContextPreparation+Feedback.swift` | saves each word of feedback, a judged turn's uses at that turn's time and only on words unchanged since, hands it to the state it teaches, and reads that state for the generation in use |

extension ContextPreparation {
    func feedbackReading(for generation: ContextStoredGeneration) throws -> ContextFeedbackState.Reading {
        if let feedbackRestoreFailure { throw ContextFlowStoreError.malformedStoredValue(feedbackRestoreFailure) }
        do { return try feedback.reading(for: generation, through: Self.feedbackTimeBucket()) }
        catch {
            lastError = "Context feedback could not be reduced; repair its saved events before preparing another turn: \(error)"
            diagnostics("[context-flow] \(lastError ?? "")")
            throw error
        }
    }

    func recordFeedback(
        signal: ContextFeedbackSignal,
        atomIDs: [ContextAtomID],
        evidenceIDs: [String],
        generationID: Int64
    ) async {
        let ids = Array(Set(atomIDs)).sorted()
        guard !ids.isEmpty else { return }
        do {
            let at = Date(), bucket = try Self.feedbackTimeBucket(at)
            try await keepFeedback { ordinal in
                [ContextFeedbackEvent(
                    id: ContextStableID.digest(parts: [
                        "context-feedback-v2",
                        String(generationID),
                        String(ordinal),
                        Self.feedbackSignalName(signal),
                    ] + ids.map(\.rawValue) + evidenceIDs.sorted()),
                    atomIDs: ids,
                    signal: signal,
                    at: at,
                    timeBucket: bucket,
                    evidenceIDs: evidenceIDs
                )]
            }
        } catch {
            lastError = "context feedback persistence failed: \(error)"
            diagnostics("[context-flow] \(lastError ?? "context feedback persistence failed")")
        }
    }

    private func keepFeedback(_ events: @Sendable (Int64) -> [ContextFeedbackEvent]) async throws {
        let saved = try await store.recordFeedbackEvents(events).filter { $0.ordinal > feedbackRestoredThrough }
        guard !saved.isEmpty else { return }
        feedbackReadOrder.write {
            for event in saved { feedback.admit(event) }
            arena.healthEvents.signal()
        }
    }

    package func stillShown(_ memories: [RecalledMemory], on surface: ContextSurface) async throws
        -> (words: [ContextAtomID: String], unread: [ContextDegradedSourceNotice]) {
        guard let generation = activeStoredGeneration else { throw ContextFlowStoreError.generationNotFound(0) }
        let atoms = memories.compactMap { memory in
            generation.atoms(id: memory.id).first { $0.validToGeneration == nil && RecalledMemory.revision(of: $0.draft) == memory.revision }
        }
        let check = await Self.verifier(compiledProjectionProviders, generation: generation, surface: surface)(atoms)
        return (Dictionary(atoms.filter { !check.atomIDs.contains($0.draft.id) }.map { ($0.draft.id, $0.draft.body) },
                           uniquingKeysWith: { first, _ in first }), check.unverified)
    }

    package func recordRecallUse(_ use: RecalledUse, on surface: ContextSurface, sessionID: String, evidenceID: String) async throws -> RecalledUse? {
        guard mode != .off, !Self.isTestSession(sessionID) else { return nil }
        let standing = try await stillShown(use.leaned + use.unused, on: surface)
        if let unread = standing.unread.first { throw ContextFlowStoreError.malformedStoredValue(unread.reason) }
        if feedbackRestoreFailure != nil { await restoreFeedbackEvents() }
        if let feedbackRestoreFailure { throw ContextFlowStoreError.malformedStoredValue(feedbackRestoreFailure) }
        let stood = use.leaned.filter { standing.words[$0.id] != nil }, passed = use.unused.filter { standing.words[$0.id] != nil }
        if !stood.isEmpty {
            let mark = ContextFeedbackEvent(
                id: ContextStableID.digest(parts: ["context-recall-use", evidenceID, Self.feedbackSignalName(.expansion)]),
                atomIDs: stood.map(\.id), signal: .expansion, at: use.at, timeBucket: try Self.feedbackTimeBucket(use.at), evidenceIDs: [evidenceID])
            try await keepFeedback { _ in [mark] }
        }
        return RecalledUse(at: use.at, leaned: stood, unused: passed)
    }

    func restoreFeedbackEvents() async {
        let lifecycleID = self.lifecycleID
        _ = await feedbackReadOrder.readPublishing({ () -> Result<ContextStoredFeedback, any Error> in
            do { return .success(try await store.retainedFeedback()) }
            catch { return .failure(error) }
        }, publishIf: { result in
            guard isCurrent(lifecycleID) else { return false }
            switch result {
            case .success(let restored):
                guard restored.ordinal >= (feedback.events.last?.ordinal ?? feedbackRestoredThrough) else { return false }
                feedback = ContextFeedbackState(restored.events)
                arena.healthEvents.signal()
                feedbackRestoredThrough = restored.ordinal
                feedbackRestoreFailure = nil
            case .failure(let error):
                lastError = "context feedback restore failed: \(error)"
                feedbackRestoreFailure = lastError
                diagnostics("[context-flow] \(lastError ?? "context feedback restore failed")")
            }
            return true
        })
    }

    static func isTestSession(_ sessionID: String?) -> Bool {
        guard let id = sessionID?.lowercased() else { return false }
        return ["bench", "walk", "drive", "test"].contains { id.contains($0) }
    }

    private static func feedbackTimeBucket(_ date: Date = Date()) throws -> Int64 {
        guard let value = MemoryStrength.bucket(for: date) else {
            throw ContextFlowStoreError.malformedStoredValue("feedback date outside bucket range")
        }
        return value
    }

    private static func feedbackSignalName(_ signal: ContextFeedbackSignal) -> String {
        switch signal {
        case .expansion: "expansion"
        case .correction(.contradicts): "correction.contradicts"
        }
    }

}
