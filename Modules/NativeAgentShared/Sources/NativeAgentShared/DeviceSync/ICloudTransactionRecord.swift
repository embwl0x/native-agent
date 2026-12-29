import Foundation
// Blueprint: | `ICloudTransactionRecord.swift` | Both devices merge a transaction only for the same request, keeping its first date and evidence |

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
    public var msgId: String?
    public var actionDigest: String?
    public var retryAfter: Date?

    public func matches(action: String, msgId: String?, digest: String?) -> Bool {
        self.action == action && (msgId == nil || self.msgId == msgId) && (digest == nil || actionDigest == digest)
    }

    public init?(merging previous: Self?, id: String, action: String, state: String, at now: String,
                 attempts: Int, error: String?, response: [String: String]?, msgId: String?, actionDigest: String? = nil) {
        if let previous {
            guard previous.id == id, previous.direction == "ios_to_mac",
                  previous.matches(action: action, msgId: msgId, digest: actionDigest) else { return nil }
        }
        self.id = id
        direction = "ios_to_mac"
        self.action = action
        self.state = state
        createdAt = previous?.createdAt ?? now
        updatedAt = now
        self.attempts = max(attempts, previous?.attempts ?? 0)
        lastError = error ?? previous?.lastError
        self.response = response ?? previous?.response
        self.msgId = msgId ?? previous?.msgId
        self.actionDigest = actionDigest ?? previous?.actionDigest
    }
}
