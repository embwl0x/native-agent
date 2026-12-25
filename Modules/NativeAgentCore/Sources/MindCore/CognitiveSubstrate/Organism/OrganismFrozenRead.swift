import Foundation
// Blueprint: | `OrganismFrozenRead.swift` | Frozen body read with its held observation time, one reference to all who hold it |

public final class OrganismFrozenRead: Sendable, Equatable {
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

    public static func == (lhs: OrganismFrozenRead, rhs: OrganismFrozenRead) -> Bool {
        lhs === rhs || (lhs.fixedAt == rhs.fixedAt && lhs.snapshot == rhs.snapshot && lhs.projection == rhs.projection
            && lhs.posture == rhs.posture && lhs.toward == rhs.toward)
    }
}
