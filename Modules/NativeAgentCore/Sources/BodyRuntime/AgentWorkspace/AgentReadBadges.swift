import Synchronization
import Foundation
import PersistenceCore
import NativeAgentShared
import NativeAgentCore
// Blueprint: | `AgentReadBadges.swift` | Retain per-root read badges and publish invalidation |

package final class AgentReadBadges: Sendable {
    package static let shared = AgentReadBadges()
    private let rows = Mutex<[String: [String: (words: String, at: Date)]]>([:])

    func note(_ name: String, _ words: String, dataRoot: URL) {
        rows.withLock { rows in rows[dataRoot.standardizedFileURL.path, default: [:]][name] = (words, Date()) }
        NotificationCenter.default.post(AgentWorkspaceScreenPreview.DidChange())
    }

    func latest(_ name: String, dataRoot: URL) -> (words: String, at: Date)? {
        rows.withLock { rows in rows[dataRoot.standardizedFileURL.path]?[name] }
    }

    package func note(_ result: JSONValue, dataRoot: URL) {
        guard case .object(let row) = result, row["status"] == .string("completed") else { return }
        if case .array(let messages)? = row["messages"] {
            let text = messages.prefix(4).compactMap { message -> String? in
                guard case .object(let message) = message, case .string(let subject)? = message["subject"],
                      case .string(let sender)? = message["sender"] else { return nil }
                return AgentScreen.clip(sender, 28) + " — " + AgentScreen.clip(subject, 70)
            }.joined(separator: "; ")
            note("mail.previews", text, dataRoot: dataRoot)
        }
        guard case .int(let total)? = row["inbox_total"] else { return }
        let words = if case .int(let unread)? = row["inbox_unread"] { "\(unread) unread of \(total)" } else { "\(total)" }
        note("mail", words, dataRoot: dataRoot)
    }
}
