import Foundation

// Blueprint: | `PhoneRequest.swift` | `PhoneRequest` and `PhoneRequestResult`: typed signed bodies over the device chat lane; an ask for a photo or a place waits until it is answered or taken back, a settings change names the open session and the value it replaces |

public struct PhoneRequest: Codable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case currentLocation = "location.current", pickPhoto = "photo.pick", capturePhoto = "photo.capture"
        case settingsRead = "settings.read", settingsWrite = "settings.write"
        case withdraw = "ask.withdraw"

        public var isSettings: Bool { self == .settingsRead || self == .settingsWrite }
        public var isAsk: Bool { self == .currentLocation || self == .pickPhoto || self == .capturePhoto }
    }
    public static let messageKind = "phone_request"
    public static let alertScreen = "phone_request"
    private static let endsWithoutWaiting: TimeInterval = 120
    public let id: String
    public let kind: Kind
    public let params: [String: String]
    public private(set) var expiresAt: Date
    public private(set) var why: String? = nil
    public private(set) var waits: Bool? = nil

    public var devices: [String]?
    public var session: String?
    public var expected: String?

    public var staysUntilAnswered: Bool { waits == true }
    public var askedAt: Date { expiresAt.addingTimeInterval(-Self.endsWithoutWaiting) }

    public init(ask kind: Kind, why: String?) {
        id = UUID().uuidString
        self.kind = kind
        params = [:]
        expiresAt = Date().addingTimeInterval(Self.endsWithoutWaiting)
        self.why = why
        waits = true
    }

    public init(withdrawing request: String) {
        id = UUID().uuidString
        kind = .withdraw
        params = ["request": request]
        expiresAt = Date().addingTimeInterval(Self.endsWithoutWaiting)
        waits = true
    }

    public init(setting kind: Kind, params: [String: String], session: String?, expected: String?) {
        id = UUID().uuidString
        self.kind = kind
        self.params = params
        self.session = session
        self.expected = expected
        expiresAt = Date()
    }

    public mutating func address(_ recipients: [String], at sent: Date) {
        devices = recipients
        if kind.isSettings { expiresAt = sent.addingTimeInterval(kind == .settingsRead ? 20 : 60) }
    }
}

public struct PhoneRequestResult: Codable, Sendable {
    public enum Status: String, Codable, Sendable { case completed, denied, cancelled, expired, failed }
    public static let messageKind = "phone_request_result"
    public let requestID: String
    public let status: Status
    public let values: [String: String]
    public let message: String?
    public var session: String?
    public var previous: MobileAppSetting?

    public init(requestID: String, status: Status, values: [String: String] = [:], message: String? = nil) {
        self.requestID = requestID
        self.status = status
        self.values = values
        self.message = message
    }
}
