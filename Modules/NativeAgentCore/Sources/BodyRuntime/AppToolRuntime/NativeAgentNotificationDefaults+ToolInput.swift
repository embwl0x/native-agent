import Foundation
import PersistenceCore
// Blueprint: | `NativeAgentNotificationDefaults+ToolInput.swift` | `NativeAgentNotificationDefaults`: `parseInput` |

extension NativeAgentNotificationDefaults {
    public static func parseInput(
        _ input: [String: JSONValue],
        toolName: String
    ) throws -> Note {
        let resolvedTitle = Self.title(input["title"]?.scalarText)
        guard let message = input["message"]?.scalarText else {
            throw NotificationInputError.missingMessage(toolName)
        }
        guard !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw NotificationInputError.emptyMessage(toolName)
        }
        return Note(title: resolvedTitle, subtitle: input["subtitle"]?.scalarText, message: message)
    }
}

private enum NotificationInputError: LocalizedError {
    case missingMessage(String)
    case emptyMessage(String)

    var errorDescription: String? {
        switch self {
        case .missingMessage(let tool):
            return "\(tool) requires a 'message' argument"
        case .emptyMessage(let tool):
            return "\(tool) received 'message' but it was empty — send the notification body text"
        }
    }
}
