import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `HandSense.swift` | `HandSense`: what the user changed by hand at the door reaches the agent's attention as a `world` line on the door `hand`, in the words a card would use; an answered card is not one, since its answer returns to the agent |

enum HandSense {
    static func felt(page: String, tool: String, input: [String: JSONValue], reply: JSONValue, read: Bool, dataRoot: URL) {
        let result = ToolResult(reply)
        let action = tool == "app" ? input["action"]?.stringValue ?? tool : tool
        guard !read, result.outcome == .succeeded, !result.isOpen, result.effects != ToolFailureError.Effects.none,
              !action.hasPrefix("inbox.") else { return }
        let answer = reply.objectValue?["result"] ?? reply
        let words = answer.objectValue?["confirmation"]?.stringValue ?? ChatToolOutcome.explanation(answer)
        Attention.post(Happening(.world, subject: "hand:" + page, door: "hand", who: "the user",
            words: "The user did this by hand on \(page): " + ApprovalWords.call(tool: tool, input: .object(input)).says
                + (words.map { ". " + $0 } ?? ""),
            once: "hand:" + UUID().uuidString.lowercased()), dataRoot: dataRoot)
    }
}
