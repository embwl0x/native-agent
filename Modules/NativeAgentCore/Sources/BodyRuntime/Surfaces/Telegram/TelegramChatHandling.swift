import Foundation
import PersistenceCore
import NativeAgentCore
import NativeAgentShared

// Blueprint: | `TelegramChatHandling.swift` | Sender identity stays separate from chat identity; what the message hands over from others travels beside its words; handlers return reply faces |


public typealias TelegramChatProgressSink = @Sendable (TurnStreamEvent) async -> Void

public struct TelegramReplyFile: Sendable, Equatable {
    public let path: String
    public let wordsBefore: Int?
}

public struct TelegramChatAttemptContext: Sendable {
    public let turn: Turn
    public let inHand: InHand?
    public let fromUserId: Int?
    public var sessionId: String? { turn.session }
    public var runId: String { turn.run }
    public let threadId: Int?
    public let suppressUserAppend: Bool

    public init(
        turn: Turn,
        inHand: InHand? = nil,
        fromUserId: Int? = nil,
        suppressUserAppend: Bool = false,
        threadId: Int? = nil
    ) {
        self.turn = turn
        self.inHand = inHand
        self.fromUserId = fromUserId
        self.threadId = threadId
        self.suppressUserAppend = suppressUserAppend
    }
}

public typealias TelegramProgressChatHandlerWithAttachments = @Sendable (
    _ chatId: Int,
    _ text: String,
    _ attachments: [TelegramMediaAttachment],
    _ context: TelegramChatAttemptContext
) async throws -> (reply: String, files: [TelegramReplyFile], readBy: String?)
