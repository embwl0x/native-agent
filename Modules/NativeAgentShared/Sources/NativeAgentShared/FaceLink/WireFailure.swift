import Foundation
// Blueprint: | `WireFailure.swift` | Structured face failure and localized detail |

public struct WireFailure: Codable, Sendable, Equatable, LocalizedError {
    public var code: String
    public var message: String
    public var cause: String?
    public var effects: FaceEffects
    public var committed: [FaceCommittedField]?
    public var fields: [String: String]?
    public var errorDescription: String? { message }
    public init(code: String, message: String, cause: String?, effects: FaceEffects,
                committed: [FaceCommittedField]? = nil, fields: [String: String]? = nil) {
        self.code = code
        self.message = message
        self.cause = cause
        self.effects = effects
        self.committed = committed
        self.fields = fields
    }
}
