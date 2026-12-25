import Foundation

// Blueprint: | `UserMessageIntentSignals.swift` | `UserMessageIntentSignals`: lexical signals grant no effect authority; the window and the body read one control-phrase match |

public enum UserMessageIntentSignals {
    public static let controlHandoffCommands = [
        "let me take over", "stop, i got it", "stop i got it",
    ]

    public static func isControlHandoff(_ text: String) -> Bool {
        let command = text.lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: ".!"))
            .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return controlHandoffCommands.contains(command)
    }

    public static func isTakeOver(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .range(of: #"^(?:please )?(?:(?:can|could|will|would) you )?(?:please )?take over(?:$|[\s,:.!?])"#,
                   options: .regularExpression) != nil
    }

    public static func controlHandoffReply(lastActivity: String?) -> String {
        let activity = lastActivity?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let activity, !activity.isEmpty {
            return "I released control. Last recorded step: \(String(activity.prefix(180))). Any in-flight change is unconfirmed."
        }
        return "I released control. I don't have a recorded stopping point for this turn. Any in-flight change is unconfirmed."
    }

}
