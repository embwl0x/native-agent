// Blueprint: | `SecurityOriginContext.swift` | Who sent it first, and, for an approved replay, its card and the door it was decided at |

public struct SecurityOriginContext: Codable, Sendable, Equatable {
    public struct Replay: Codable, Sendable, Equatable {
        public let card: String
        public let decidedAt: String?
        public let senderSigned: Bool?

        public init(card: String, decidedAt: String?, senderSigned: Bool?) {
            self.card = card
            self.decidedAt = decidedAt
            self.senderSigned = senderSigned
        }
    }

    public var surface: String
    public var sessionId: String?
    public var userId: String?
    public var chatId: String?
    public var deviceId: String?
    public var source: String?
    public var isRemote: Bool?
    public var commandSignatureVerified: Bool?
    public var replay: Replay?

    public init(
        surface: String,
        sessionId: String? = nil,
        userId: String? = nil,
        chatId: String? = nil,
        deviceId: String? = nil,
        source: String? = nil,
        isRemote: Bool? = nil,
        commandSignatureVerified: Bool? = nil,
        replay: Replay? = nil
    ) {
        self.surface = surface
        self.sessionId = sessionId
        self.userId = userId
        self.chatId = chatId
        self.deviceId = deviceId
        self.source = source
        self.isRemote = isRemote
        self.commandSignatureVerified = commandSignatureVerified
        self.replay = replay
    }
}
