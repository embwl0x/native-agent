import NativeAgentShared

import Foundation
import PersistenceCore

// Blueprint: | `CognitiveSubstrate+AttentionSignals.swift` | Bounded resident attention and removal of forgotten memory nodes and cooldowns |

extension CognitiveSubstrate {
    func makeAttentionSignals(at date: Date) -> CognitiveAttentionSignals? {
        guard configuration.enabled else { return nil }

        let dyn = dynamics
        let currentAffect = configuration.replyFeelings ? projectedAffect(at: date, dynamics: dyn) : CognitiveAffectState()
        let mood = configuration.replyFeelings ? derivedMood(at: date, dynamics: dyn, affect: currentAffect) : CognitiveMoodReading(valence: 0, basis: 0)
        let hotItems = (configuration.replyAssociations ? field.peekDecayedNodes(at: date) : [])
            .filter { workspaceEligible($0) }
            .map { candidate in
                (
                    node: candidate,
                    score: workspaceScore(
                        for: candidate,
                        mood: mood,
                        affect: currentAffect
                    )
                )
            }
            .sorted { $0.score > $1.score }
            .prefix(max(1, configuration.maximumWorkspaceItems))

        let completion = unresolvedQuestionFromPendingCompletion(at: date)

        var memoryActivation: [String: Double] = [:]
        for item in hotItems {
            let recordIDs = Self.memoryRecordIDs(from: item.node)
            guard !recordIDs.isEmpty else { continue }
            let activation = (item.node.activation).clamped01()
            for recordID in recordIDs {
                memoryActivation[recordID] = max(memoryActivation[recordID] ?? 0, activation)
            }
        }

        let signals = CognitiveAttentionSignals(
            unresolvedQuestion: completion?.question,
            completionWindow: completion?.window,
            memoryActivation: memoryActivation,
            suppressedMemory: suppressedMemoryAssociations()
        )
        return signals.isEmpty ? nil : signals
    }

    func publishAttentionProjection(at date: Date) {
        dependencies.attentionProjectionSink(
            makeAttentionSignals(at: date)
        )
    }

    package func removeForgottenMemoryNodes(_ recordIDs: Set<String>) async -> Bool {
        let normalized = Set(recordIDs.map(MemoryStorage.contextRecordID).filter { !$0.isEmpty })
        guard !normalized.isEmpty else { return false }
        repeat {
            await waitForLifecycleHold()
            await waitForMaintenanceTransition(includingReplay: true)
        } while restoreInFlight || forgettingInFlight
        let evicted = field.evictNodes { !normalized.isDisjoint(with: Self.memoryRecordIDs(from: $0)) }
        guard removeForgottenRefeelEntries(normalized) || evicted > 0 else { return false }
        if let pendingCompletion, field.node(forKey: pendingCompletion.nodeKey) == nil {
            self.pendingCompletion = nil
        }
        let now = dependencies.now()
        markDirty(at: now)
        publishAttentionProjection(at: now)
        if configuration.persistenceEnabled {
            await notingPersistence("snapshot") { try await persistAffectAndNodes() }
        }
        return true
    }

    private func unresolvedQuestionFromPendingCompletion(at now: Date) -> (question: String, window: OpenCompletionRead)? {
        guard let window = openCompletion(at: now), let pending = pendingCompletion,
              let node = field.node(forKey: pending.nodeKey) else { return nil }

        let summary = node.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !summary.isEmpty else { return nil }
        let snippet = TextClipping.prefixOrWhole(summary, maxCharacters: 150)
        return ("Still waiting to see how this landed: \(snippet)", window)
    }


    static func memoryRecordIDs(from node: CognitiveNode) -> [String] {
        memoryRecordIDs(metadata: node.metadata, subject: node.subjectReference)
    }

    static func memoryRecordIDs(metadata: [String: JSONValue], subject: CognitiveSubjectReference) -> [String] {
        var ids = memoryRecordIDs(fromEventMetadata: metadata)
        let subjectType = subject.type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if subjectType == "memory" || subjectType == "memory_record" {
            let recordID = MemoryStorage.contextRecordID(subject.id)
            if !recordID.isEmpty { ids.append(recordID) }
        }

        var seen: Set<String> = []
        return ids.filter { seen.insert($0).inserted }
    }
}
