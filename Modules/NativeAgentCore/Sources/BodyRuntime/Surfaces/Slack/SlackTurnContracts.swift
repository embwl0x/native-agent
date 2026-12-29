import NativeAgentShared
import NativeAgentCore
// Blueprint: | `SlackTurnContracts.swift` | Slack inbound messages, files and what they share from others with who wrote it, socket replies, progress sinks, helper-event intake and handler contract. |

struct SlackInboundFile: Sendable, Codable, Equatable {
    let downloadURL: String?
    let mimeType: String?
    let name: String?
    let byteSize: Int?
}


struct SlackInboundShare: Sendable, Codable, Equatable {
    let writer: String
    let words: String
}


struct SlackInboundMessage: Sendable, Codable, Equatable {
    let eventId: String
    let teamId: String
    let channelId: String
    let userId: String
    let userName: String?
    let eventType: String
    let text: String
    let ts: String
    let threadTs: String?
    let channelType: String?
    let isDirectMessage: Bool
    let files: [SlackInboundFile]
    let shares: [SlackInboundShare]
    var attachments: [MultimodalAttachment]
    let opensReplyThread: Bool

    init(
        eventId: String,
        teamId: String,
        channelId: String,
        userId: String,
        userName: String? = nil,
        eventType: String,
        text: String,
        ts: String,
        threadTs: String?,
        channelType: String?,
        isDirectMessage: Bool,
        files: [SlackInboundFile] = [],
        shares: [SlackInboundShare] = [],
        attachments: [MultimodalAttachment] = [],
        opensReplyThread: Bool = true
    ) {
        self.eventId = eventId
        self.teamId = teamId
        self.channelId = channelId
        self.userId = userId
        self.userName = userName
        self.eventType = eventType
        self.text = text
        self.ts = ts
        self.threadTs = threadTs
        self.channelType = channelType
        self.isDirectMessage = isDirectMessage
        self.files = files
        self.shares = shares
        self.attachments = attachments
        self.opensReplyThread = opensReplyThread
    }

    enum CodingKeys: String, CodingKey {
        case eventId, teamId, channelId, userId, userName, eventType, text, ts, threadTs
        case channelType, isDirectMessage, files, shares, opensReplyThread
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        eventId = try values.decode(String.self, forKey: .eventId)
        teamId = try values.decode(String.self, forKey: .teamId)
        channelId = try values.decode(String.self, forKey: .channelId)
        userName = try values.decodeIfPresent(String.self, forKey: .userName)
        userId = try values.decode(String.self, forKey: .userId)
        eventType = try values.decode(String.self, forKey: .eventType)
        text = try values.decode(String.self, forKey: .text)
        ts = try values.decode(String.self, forKey: .ts)
        threadTs = try values.decodeIfPresent(String.self, forKey: .threadTs)
        channelType = try values.decodeIfPresent(String.self, forKey: .channelType)
        isDirectMessage = try values.decode(Bool.self, forKey: .isDirectMessage)
        files = try values.decode([SlackInboundFile].self, forKey: .files)
        shares = try values.decodeIfPresent([SlackInboundShare].self, forKey: .shares) ?? []
        opensReplyThread = try values.decode(Bool.self, forKey: .opensReplyThread)
        attachments = []
    }

    var isAnswer: Bool { eventType == "answer" }

    static func answer(_ run: String, team: String, channel: String, user: String?, thread: String?) -> Self {
        .init(eventId: "answer:" + run, teamId: team, channelId: channel, userId: user ?? "",
              eventType: "answer", text: "", ts: "", threadTs: thread, channelType: nil,
              isDirectMessage: channel.hasPrefix("D"), opensReplyThread: false)
    }

    var isOthers: Bool { text.isEmpty && files.isEmpty && !shares.isEmpty }
    var words: String { isOthers ? "Shared from Slack." : text }
    var inHand: InHand? {
        InHand.handed(shares.map { .init(what: "A Slack message the sender shared", writer: $0.writer, words: $0.words) }, in: "Slack")
    }

    var sessionKey: String {
        if let threadTs = replyThreadTs {
            return "thread:\(teamId):\(channelId):\(threadTs)"
        }
        return "conversation:\(teamId):\(channelId)"
    }

    var replyThreadTs: String? {
        normalizedThreadTs ?? (opensReplyThread && !isDirectMessage ? threadAnchorTs : nil)
    }

    var threadAnchorTs: String? {
        ts.trimmedNonEmpty
    }

    var normalizedThreadTs: String? {
        threadTs.trimmedNonEmpty
    }
}

enum SlackSocketModeReply: Sendable, Equatable {
    case prepared(SlackPreparedReply)
    case readBy(String)
    case silent
}


typealias SlackChatProgressSink = @Sendable (TurnStreamEvent) async -> Void

public typealias SlackBotEventIntake = @Sendable (_ channelId: String, _ text: String, _ userId: String, _ eventId: String) async throws -> Void

typealias SlackProgressChat = @Sendable (
    _ message: SlackInboundMessage,
    _ attachmentNotice: String?,
    _ sessionId: String,
    _ turn: Turn
) async throws -> SlackSocketModeReply
