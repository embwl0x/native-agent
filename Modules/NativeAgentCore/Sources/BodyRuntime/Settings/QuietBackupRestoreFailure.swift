import PersistenceCore
// Blueprint: | `QuietBackupRestoreFailure.swift` | Typed backup restore failure and effect evidence |

public struct QuietBackupRestoreFailure: Error {
    public let detail: String
    public let fields: [String: JSONValue]
    public var refusal: JSONValue {
        .object(fields.merging(["status": .string("failed"), "detail": .string(detail), "effects": .string("none")]) { $1 })
    }
}
