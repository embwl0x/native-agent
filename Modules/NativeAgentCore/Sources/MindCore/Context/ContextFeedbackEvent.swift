import Foundation
import NativeAgentCore
// Blueprint: | `ContextFeedbackEvent.swift` | One saved word of feedback on chosen context: used or corrected, when, and on what evidence |

public enum ContextCorrectionEffect: String, Codable, Sendable {
    case contradicts
}

public enum ContextFeedbackSignal: Codable, Equatable, Sendable {
    case expansion
    case correction(ContextCorrectionEffect)
}

public struct ContextFeedbackEvent: Codable, Equatable, Sendable {
    public let id: String
    public let atomIDs: [ContextAtomID]
    public let signal: ContextFeedbackSignal
    public let at: Date
    public let timeBucket: Int64
    public let evidenceIDs: [String]

    public init(
        id: String,
        atomIDs: [ContextAtomID],
        signal: ContextFeedbackSignal,
        at: Date,
        timeBucket: Int64,
        evidenceIDs: [String] = []
    ) {
        self.id = id
        self.atomIDs = Array(Set(atomIDs)).sorted()
        self.signal = signal
        self.at = at
        self.timeBucket = timeBucket
        self.evidenceIDs = Array(Set(evidenceIDs)).sorted()
    }
}
