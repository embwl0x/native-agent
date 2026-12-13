// Blueprint: | `NAChatMessageFields.swift` | Shared CloudKit chat field values |

public struct NAChatMessageFields: Sendable, Equatable, Codable {
    public var recordName: String
    public var direction: String
    public var sessionId: String?
    public var text: String
    public var payloadJSON: String
    public var createdAt: String
    public var senderDevice: String
    public var kind: String?
    public var notificationTitle: String?
    public var notificationScreen: String?
    public var notificationEventID: String?

    public init(
        recordName: String,
        direction: String,
        sessionId: String?,
        text: String,
        payloadJSON: String,
        createdAt: String,
        senderDevice: String,
        kind: String?,
        notificationTitle: String? = nil,
        notificationScreen: String? = nil,
        notificationEventID: String? = nil
    ) {
        self.recordName = recordName
        self.direction = direction
        self.sessionId = sessionId
        self.text = text
        self.payloadJSON = payloadJSON
        self.createdAt = createdAt
        self.senderDevice = senderDevice
        self.kind = kind
        self.notificationTitle = notificationTitle
        self.notificationScreen = notificationScreen
        self.notificationEventID = notificationEventID
    }
}

