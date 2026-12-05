import Foundation
import NativeAgentCore
import MindCore
// Blueprint: | `TelegramCommandSender.swift` | Checked Telegram command sends to a selected chat or topic. |

/// Saved configuration identifies the user; a chat allowlist never gives other members that identity.
public struct TelegramCommandSender: Sendable {
    public let turn: Turn
    public let sender: String
    public let isOwner: Bool

    public init(turn: Turn, dataRoot: URL) throws {
        guard turn.fileAccess != "read_only" else {
            throw TelegramBotError.underlying("This Telegram request is read-only; nothing changed.")
        }
        guard let envelope = turn.envelope, envelope.surface == "telegram", envelope.workIdentity != nil,
              let chat = envelope.verifiedChatId, Int64(chat) != nil,
              let sender = envelope.verifiedUserId, let id = Int64(sender), id > 0 else {
            throw TelegramBotError.underlying("Telegram command has no verified sender; nothing changed.")
        }
        guard let config = try TelegramConfig.loadSavedConfiguration(dataRoot: dataRoot, resolveCredential: false) else {
            throw TelegramBotError.notConfigured
        }
        self.sender = sender
        isOwner = config.ownerUserId == id
        if isOwner { self.turn = turn }
        else {
            let steering = PeerDataTaint(dataRoot: turn.dataRoot, restoring: (turn.peerSteering?.checkpointSources ?? []) + ["telegram:" + sender])
            self.turn = turn.with(\.peerSteering, steering)
        }
    }

    public func requireOwner() throws {
        guard isOwner else {
            throw TelegramBotError.underlying("Only the single verified Telegram user can change the Chat model, Think or Fast. Nothing changed. Review allowed user IDs on the Mac if no single user is configured.")
        }
    }
}
