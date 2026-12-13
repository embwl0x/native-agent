// Blueprint: | `SnapshotFileDigest.swift` | Snapshot payload and phone wire digests. |

struct SnapshotFileDigest: Codable, Equatable, Sendable {
    let payload: String
    let wire: String
    var publicationConfirmed: Bool? = nil
}
