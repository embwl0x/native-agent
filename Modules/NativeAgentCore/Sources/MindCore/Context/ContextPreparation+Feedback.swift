import Foundation
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
import DeskCore
import CryptoKit
import GRDB
// Blueprint: | `ContextPreparation+Feedback.swift` | ordered feedback replay and delivery-backed local rest |

extension ContextPreparation {
    func feedbackSnapshot(
        for generation: ContextStoredGeneration
    ) throws -> ContextFeedbackSnapshot {
        if let feedbackRestoreFailure { throw ContextFlowStoreError.malformedStoredValue(feedbackRestoreFailure) }
        let bucket = try Self.feedbackTimeBucket()
        if let cachedFeedback, cachedFeedback.generationID == generation.generation.id,
           cachedFeedback.timeBucket == bucket {
            return cachedFeedback.snapshot
        }
        var seenSeedIDs: Set<ContextAtomID> = []
        let seeds = generation.atoms.compactMap { atom -> ContextFeedbackSeed? in
            guard seenSeedIDs.insert(atom.draft.id).inserted else { return nil }
            return ContextFeedbackSeed(
                atomID: atom.draft.id,
                baseUtility: atom.draft.recentUsefulness,
                baseActivation: atom.draft.activation,
                baseDecay: atom.draft.decayState
            )
        }
        let validIDs = Set(seeds.map(\.atomID))
        let applicable = feedbackEvents.compactMap { stored -> ContextFeedbackEvent? in
            let event = stored.event
            let retained = event.atomIDs.filter(validIDs.contains)
            guard !retained.isEmpty else { return nil }
            return ContextFeedbackEvent(
                id: event.id,
                atomIDs: retained,
                signal: event.signal,
                timeBucket: event.timeBucket,
                evidenceIDs: event.evidenceIDs,
                sessionID: event.sessionID,
                historyMessageFingerprint: event.historyMessageFingerprint
            )
        }
        do {
            let snapshot = try feedbackReducer.rebuild(seeds: seeds, events: applicable, through: bucket)
            cachedFeedback = (generation.generation.id, bucket, snapshot)
            return snapshot
        } catch {
            lastError = "Context feedback could not be reduced; repair its saved events before preparing another turn: \(error)"
            diagnostics("[context-flow] \(lastError ?? "")")
            throw error
        }
    }

    func servedTurnsAgo(sessionID: String?, recentExchanges: [[String]]) -> [ContextAtomID: Int] {
        guard let sessionID else { return [:] }
        var distances: [String: Int] = [:]
        for (distance, words) in recentExchanges.reversed().enumerated() {
            for text in words {
                let fingerprint = ContextStableID.digest(parts: [text])
                distances[fingerprint] = min(distances[fingerprint] ?? distance, distance)
            }
        }
        var result: [ContextAtomID: Int] = [:]
        for stored in feedbackEvents.reversed() {
            let event = stored.event
            guard event.signal == .selection, event.sessionID == sessionID else { continue }
            guard let fingerprint = event.historyMessageFingerprint, let distance = distances[fingerprint] else { continue }
            for id in event.atomIDs { result[id] = min(result[id] ?? distance, distance) }
        }
        return result
    }

    func recordFeedback(
        signal: ContextFeedbackSignal,
        atomIDs: [ContextAtomID],
        evidenceIDs: [String],
        generationID: Int64,
        sessionID: String?,
        historyMessageFingerprint: String
    ) async {
        let ids = Array(Set(atomIDs)).sorted()
        guard !ids.isEmpty else { return }
        do {
            let bucket = try Self.feedbackTimeBucket()
            let saved = try await store.recordFeedbackEvent { ordinal in
                ContextFeedbackEvent(
                    id: ContextStableID.digest(parts: [
                        "context-feedback-v2",
                        String(generationID),
                        String(ordinal),
                        Self.feedbackSignalName(signal),
                    ] + ids.map(\.rawValue) + evidenceIDs.sorted()),
                    atomIDs: ids,
                    signal: signal,
                    timeBucket: bucket,
                    evidenceIDs: evidenceIDs,
                    sessionID: sessionID,
                    historyMessageFingerprint: historyMessageFingerprint
                )
            }
            guard saved.ordinal > feedbackRestoredThrough else { return }
            feedbackReadOrder.write {
                let index = feedbackEvents.lastIndex { $0.ordinal < saved.ordinal }.map { $0 + 1 } ?? 0
                feedbackEvents.insert(saved, at: index)
                if feedbackEvents.count > 4_096 {
                    feedbackEvents.removeFirst(feedbackEvents.count - 4_096)
                }
                cachedFeedback = nil
            }
        } catch {
            lastError = "context feedback persistence failed: \(error)"
            diagnostics("[context-flow] \(lastError ?? "context feedback persistence failed")")
            return
        }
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
                guard restored.ordinal >= (feedbackEvents.last?.ordinal ?? feedbackRestoredThrough) else { return false }
                feedbackEvents = restored.events
                feedbackRestoredThrough = restored.ordinal
                cachedFeedback = nil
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
        case .selection: "selection"
        case .expansion: "expansion"
        case .correction(.contradicts): "correction.contradicts"
        }
    }

}
