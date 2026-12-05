import Foundation
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `CognitiveAttentionSignals.swift` | Attention cues, candidate scores and token budgets |

public struct CognitiveAttentionSignals: Sendable, Equatable {
    // Immutable fields preserve the initializer's bounding contract.
    public let terms: [String: Double]
    public let unresolvedQuestion: String?
    public let completionWindow: CognitiveSubstrate.OpenCompletionRead?
    public let activeTask: String?
    public let goal: String?
    /// Keep Desk pursuit intent out of ordinary relevance; explicit work queries still reach its context projection.
    public let residentWorkIntent: Bool
    public let memoryActivation: [String: Double]
    /// Carry at most 48 owner-capped memory suppression signatures; an empty signature suppresses every context.
    public let suppressedMemory: [String: [[String]]]

    public var isEmpty: Bool {
        terms.isEmpty && unresolvedQuestion == nil && activeTask == nil
            && goal == nil
            && memoryActivation.isEmpty
            && suppressedMemory.isEmpty
    }
    public func suppressedMemoryRecordIDs(for message: String) -> Set<String> {
        guard !suppressedMemory.isEmpty else { return [] }
        let terms = CognitiveSubstrate.associationTerms(in: message)
        return Set(suppressedMemory.compactMap { id, signatures in
            signatures.contains { CognitiveSubstrate.suppressionCovers($0, messageTerms: terms) } ? id : nil
        })
    }
    public init(
        terms: [String: Double] = [:],
        unresolvedQuestion: String? = nil,
        completionWindow: CognitiveSubstrate.OpenCompletionRead? = nil,
        activeTask: String? = nil,
        goal: String? = nil,
        residentWorkIntent: Bool = false,
        memoryActivation: [String: Double] = [:],
        suppressedMemory: [String: [[String]]] = [:]
    ) {
        // Sort strength then lexical identity so equal weights cannot thrash packet fingerprints or selection caches.
        func cappedByWeight(_ dict: [String: Double], cap: Int, keyLimit: Int) -> [String: Double] {
            var entries: [(key: String, value: Double)] = dict.map { entry in
                (key: TextClipping.prefix(entry.key, to: keyLimit), value: (entry.value).clamped01())
            }
            entries.sort { lhs, rhs in
                if lhs.value == rhs.value { return lhs.key < rhs.key }
                return lhs.value > rhs.value
            }
            var result: [String: Double] = [:]
            for entry in entries.prefix(cap) {
                result[entry.key] = max(result[entry.key] ?? 0, entry.value)
            }
            return result
        }
        self.terms = cappedByWeight(terms, cap: 16, keyLimit: 64)
        self.unresolvedQuestion = unresolvedQuestion.map { TextClipping.prefix($0, to: 200) }
        self.completionWindow = completionWindow
        self.activeTask = activeTask.map { TextClipping.prefix($0, to: 200) }
        self.goal = goal.map { TextClipping.prefix($0, to: 200) }
        self.residentWorkIntent = residentWorkIntent
        self.memoryActivation = cappedByWeight(memoryActivation, cap: 32, keyLimit: 128)
        self.suppressedMemory = suppressedMemory
    }
}
