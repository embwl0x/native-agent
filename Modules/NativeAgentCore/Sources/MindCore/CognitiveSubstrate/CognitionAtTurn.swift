import Foundation
import PersistenceCore
// Blueprint: | `CognitionAtTurn.swift` | Fixed-time cognition, body posture and turn presentation |

public struct CognitionAtTurn: Sendable, Equatable {
    public let fixedAt: Date
    public let capsule: CognitiveCapsule?
    public let posture: OrganismBehaviorPosture?
    public let capsulePresentationCommit: CognitiveCapsulePresentationCommit?
    /// Trace `mind.why` only after delivery so previews cannot claim a cue was read.
    public let why: JSONValue?

    public init(
        fixedAt: Date,
        capsule: CognitiveCapsule?,
        posture: OrganismBehaviorPosture?,
        capsulePresentationCommit: CognitiveCapsulePresentationCommit? = nil,
        why: JSONValue? = nil
    ) {
        self.fixedAt = fixedAt
        self.capsule = capsule
        self.posture = posture
        self.capsulePresentationCommit = capsulePresentationCommit
        self.why = why
    }
    public var isEmpty: Bool { capsule == nil && posture == nil }
}
