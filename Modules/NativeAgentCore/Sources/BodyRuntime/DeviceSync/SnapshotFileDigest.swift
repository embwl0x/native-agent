// Blueprint: | `SnapshotFileDigest.swift` | Snapshot payload and phone wire digests. |

/// Cached digests cannot prove file integrity after external replacement; reconcile exact phone-readable files on observation and repair.
struct SnapshotFileDigest: Codable, Equatable, Sendable {
    let payload: String
    let wire: String
}
