// Blueprint: | `MacSnapshotRead.swift` | Mac capture revision and decoded payload |

/// Snapshot age comes from the Mac's capture revision, never phone request/arrival order.
struct MacSnapshotRead<Value: Decodable & Sendable>: Decodable, Sendable {
    let revision: Double
    let value: Value
}
