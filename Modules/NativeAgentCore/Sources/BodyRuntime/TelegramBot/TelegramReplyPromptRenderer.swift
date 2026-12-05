import Foundation
// Blueprint: | `TelegramReplyPromptRenderer.swift` | Prompt rendering for quoted Telegram replies. |

public enum TelegramReplyPromptRenderer {
    public static func messageWithReplyContext(
        text: String,
        replyTo: TelegramReplyContext?
    ) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let replyTo,
              let rawQuote = replyTo.previewText?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawQuote.isEmpty
        else { return text }

        let quoteLimit = 900
        let clippedQuote: String
        if rawQuote.count > quoteLimit {
            clippedQuote = String(rawQuote.prefix(quoteLimit)) + "..."
        } else {
            clippedQuote = rawQuote
        }
        // is_bot identifies any bot; group replies may quote another bot without proving this assistant's identity.
        let source = replyTo.fromIsBot == true
            ? "a Telegram bot message"
            : "a Telegram message"
        let userLine = trimmed.isEmpty ? "(empty message)" : trimmed
        return """
        [Telegram reply context]
        The user replied to \(source) #\(replyTo.messageId):
        "\(clippedQuote)"
        [/Telegram reply context]

        User message: \(userLine)
        """
    }
}
