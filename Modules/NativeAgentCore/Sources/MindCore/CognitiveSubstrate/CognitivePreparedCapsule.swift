import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `CognitivePreparedCapsule.swift` | Prepared capsule and its presentation commit |

public struct CognitiveCapsulePresentationCommit: Sendable, Equatable {
    public let mindEpoch: UInt64
    public let fixedAt: Date
    public let expected: CognitiveCapsulePresentationState
    public let next: CognitiveCapsulePresentationState
    public let feelingFrameShown: Bool

    public init(
        mindEpoch: UInt64,
        fixedAt: Date,
        expected: CognitiveCapsulePresentationState,
        next: CognitiveCapsulePresentationState,
        feelingFrameShown: Bool
    ) {
        self.mindEpoch = mindEpoch
        self.fixedAt = fixedAt
        self.expected = expected
        self.next = next
        self.feelingFrameShown = feelingFrameShown
    }
}

public struct CognitivePreparedCapsule: Sendable, Equatable {
    public let capsule: CognitiveCapsule
    public let presentationCommit: CognitiveCapsulePresentationCommit?
    /// Cue explanations reach traces only, never provider prompts.
    public let why: JSONValue?

    public init(
        capsule: CognitiveCapsule,
        presentationCommit: CognitiveCapsulePresentationCommit? = nil,
        why: JSONValue? = nil
    ) {
        self.capsule = capsule
        self.presentationCommit = presentationCommit
        self.why = why
    }
    public var nonEmptyCapsule: CognitiveCapsule? {
        capsule.dynamicContext.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : capsule
    }
}
