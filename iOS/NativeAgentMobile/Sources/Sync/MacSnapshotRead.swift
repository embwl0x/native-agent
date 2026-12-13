// Blueprint: | `MacSnapshotRead.swift` | Mac capture revision and decoded payload |

struct MacSnapshotRead<Value: Decodable & Sendable>: Decodable, Sendable {
    let revision: Double
    let value: Value
}
