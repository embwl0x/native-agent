import Foundation
import PersistenceCore
import NativeAgentCore

// Blueprint: | `TelegramChatHandling.swift` | Sender identity stays separate from chat identity; handlers return reply faces |


public typealias TelegramChatProgressSink = @Sendable (TurnStreamEvent) async -> Void

public struct TelegramChatAttemptContext: Sendable {
    public let turn: Turn
    public let replyTo: TelegramReplyContext?
    public let fromUserId: Int?
    public var sessionId: String? { turn.session }
    public var runId: String { turn.run }
    public let threadId: Int?
    public let suppressUserAppend: Bool

    public init(
        turn: Turn,
        replyTo: TelegramReplyContext? = nil,
        fromUserId: Int? = nil,
        suppressUserAppend: Bool = false,
        threadId: Int? = nil
    ) {
        self.turn = turn
        self.replyTo = replyTo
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
) async throws -> (reply: String, imagePaths: [String], readBy: String?)
