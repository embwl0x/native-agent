import Foundation
// Blueprint: | `OrganismFrozenRead.swift` | Frozen body read with its held observation time |

public struct OrganismFrozenRead: Sendable, Equatable {
    public let fixedAt: Date
    public let snapshot: OrganismSnapshot
    public let projection: OrganismReadout
    public let posture: OrganismBehaviorPosture?
    public let toward: OrganismTowardRead?

    public init(
        fixedAt: Date,
        snapshot: OrganismSnapshot,
        projection: OrganismReadout,
        posture: OrganismBehaviorPosture?,
        toward: OrganismTowardRead?
    ) {
        self.fixedAt = fixedAt
        self.snapshot = snapshot
        self.projection = projection
        self.posture = posture
        self.toward = toward
    }
}
