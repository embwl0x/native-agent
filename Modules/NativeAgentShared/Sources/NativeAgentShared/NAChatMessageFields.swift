// Blueprint: | `NAChatMessageFields.swift` | Shared CloudKit chat field values |

/// `payloadJSON` owns the encoded message; scalar fields let CloudKit filter and deduplicate without decoding it.
public struct NAChatMessageFields: Sendable, Equatable, Codable {
    public var recordName: String   // CKRecord.ID.recordName == message id
    public var direction: String    // mac2ios | ios2mac
    public var sessionId: String?
    public var text: String
    public var payloadJSON: String  // full encoded BridgeMessage (lossless)
    public var createdAt: String    // ISO 8601
    public var senderDevice: String // "mac" | "ios"
    public var kind: String?        // metadata["kind"], if any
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

