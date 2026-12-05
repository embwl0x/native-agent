import NativeAgentShared
// Blueprint: | `ICloudBridgeRejectedMessage.swift` | Rejected message identity and its expected reply |

struct ICloudBridgeRejectedMessage: Sendable {
    let messageID: String
    let correlationID: String?
    let reason: String

    /// Signed unread expiry proves nothing ran; only the user may authorize a fresh send.
    var isExpiredRequest: Bool { reason == "request_expired" }

    var userMessage: String {
        if isExpiredRequest {
            return "Your Mac received this after its request window expired. It wasn't started."
        }
        if reason == "clock_ahead" {
            return "Mac reply rejected: its timestamp is in the future. Check both devices' clocks and try again."
        }
        if reason == "stale timestamp" {
            return "Mac reply rejected: stale timestamp. Check both devices' clocks and try again."
        }
        return "Mac reply rejected: \(reason). Re-pair this iPhone with the current Mac app."
    }
}
