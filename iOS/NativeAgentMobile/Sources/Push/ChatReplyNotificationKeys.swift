// Blueprint: | `ChatReplyNotificationKeys.swift` | Sendable pairing and session keys for a reply alert |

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
