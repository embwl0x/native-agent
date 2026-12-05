// Blueprint: | `ChatReplyNotificationKeys.swift` | Sendable pairing and session keys for a reply alert |

/// Extract Sendable reply keys before actor hops; the notification dictionary never crosses isolation.
struct ChatReplyNotificationKeys: Sendable {
    let source: String?
    let correlationID: String?
    let sessionID: String?

    init(userInfo: [AnyHashable: Any]) {
        source = NativeAgentRemoteNotificationPayload.string(
            directKey: "source", cloudKitRecordKey: "notificationSource", in: userInfo)
        correlationID = NativeAgentRemoteNotificationPayload.string(
            directKey: "correlationId", cloudKitRecordKey: "notificationCorrelationId", in: userInfo)
        sessionID = NativeAgentRemoteNotificationPayload.string(
            directKey: "sessionId", cloudKitRecordKey: "notificationSessionId", in: userInfo)
    }
}
