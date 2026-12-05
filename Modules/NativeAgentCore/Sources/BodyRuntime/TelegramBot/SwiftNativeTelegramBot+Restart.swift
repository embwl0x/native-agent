import Foundation
// Blueprint: | `SwiftNativeTelegramBot+Restart.swift` | Telegram restart command admission and reply settlement. |

extension SwiftNativeTelegramBot {
    func dispatchRestartCommand(
        args: [String],
        chatId: Int?,
        fromUserId: Int?,
        chatType: String?
    ) async -> TelegramSlashDispatchOutcome {
        guard let restart = completenessDeps?.restart else {
            return TelegramSlashDispatchOutcome(
                reply: "restart is not wired in this build. Restart NativeAgent from the Mac app."
            )
        }
        guard chatType == "private" else {
            return TelegramSlashDispatchOutcome(
                reply: "Send /restart in a private chat from the bot's single configured Telegram account."
            )
        }
        let owner: Int64?
        do { owner = try restart.ownerUserId() }
        catch { return TelegramSlashDispatchOutcome(reply: "Restart unavailable: \(error.localizedDescription)") }
        guard let chatId, let owner, owner == Int64(chatId) else {
            return TelegramSlashDispatchOutcome(
                reply: "Send /restart in a private chat from the bot's single configured Telegram account."
            )
        }
        // Private-chat sender and chat IDs must match; missing identity fails closed.
        guard let fromUserId, Int64(fromUserId) == Int64(chatId) else {
            return TelegramSlashDispatchOutcome(
                reply: "Send /restart in a private chat from the bot's single configured Telegram account."
            )
        }
        let reasonText = args.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return await restart.requestRestart(
            reason: reasonText.isEmpty ? "telegram /restart" : reasonText
        )
    }

}
