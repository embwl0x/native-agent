// Blueprint: | `ICloudTransactionRecord.swift` | Durable request and response identity and state |

public struct ICloudTransactionRecord: Codable, Identifiable, Sendable {
    public var id: String
    public var direction: String
    public var action: String
    public var state: String
    public var createdAt: String
    public var updatedAt: String
    public var attempts: Int
    public var lastError: String?
    public var response: [String: String]?
    /// Bind the phone's potentially colliding transaction ID to its exact envelope; nil fields mean unbound.
    public var msgId: String?
    /// SHA-256 over the action envelope's canonical body (sorted keys, the `signature` key removed) — the same bytes the inner HMAC covers.
    public var actionDigest: String?

    public init(
        id: String,
        direction: String,
        action: String,
        state: String,
        createdAt: String,
        updatedAt: String,
        attempts: Int = 0,
        lastError: String? = nil,
        response: [String: String]? = nil,
        msgId: String? = nil,
        actionDigest: String? = nil
    ) {
        self.id = id
        self.direction = direction
        self.action = action
        self.state = state
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.attempts = attempts
        self.lastError = lastError
        self.response = response
        self.msgId = msgId
        self.actionDigest = actionDigest
    }
}
