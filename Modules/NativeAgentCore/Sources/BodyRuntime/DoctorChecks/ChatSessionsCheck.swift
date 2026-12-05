import Foundation
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
import SenseCore
// Blueprint: | `ChatSessionsCheck.swift` | Check the canonical conversation index |

/// Missing indexes may bootstrap; unreadable or malformed rows cannot be treated as empty.
public struct ChatSessionsCheck: DoctorCheck {
    public let id: String = "chat_sessions"
    public let title: String = "Persistent Chat Sessions"
    private let root: URL

    public init(root: URL = defaultDataRoot()) {
        self.root = root
    }

    public func run() async -> CheckResult {
        let sessionsPath = DataRootPaths.chatSessionIndex(in: root)
        let count: Int
        do {
            let rows = try ChatSessionIndexFile.loadObjectRowsForMutation(at: sessionsPath)
            var rejected: [String] = []
            for (index, row) in rows.enumerated() {
                do { _ = try ChatSession(row: row) }
                catch { rejected.append("Row \(index + 1): \(error.localizedDescription)") }
            }
            guard rejected.isEmpty else { return failResult(rejected.joined(separator: "; ")) }
            count = rows.count
        } catch {
            return failResult(error.localizedDescription)
        }
        return CheckResult(source: "chat/sessions.json",
            id: id, title: title, status: "ok",
            detail: "Chat session storage is available with \(count) session(s).",
            repair: nil
        )
    }

    private func failResult(_ reason: String) -> CheckResult {
        CheckResult(source: "chat/sessions.json",
            id: id, title: title, status: "fail",
            detail: "Chat session store failed: \(reason)",
            harm: "Saved conversations cannot be found or reopened.",
            human_action: ToolFailureError.fileRepairInstruction(DataRootPaths.chatSessionIndex(in: root),
                shape: "This is a JSON array of saved chat session objects, each with its original nonempty id and saved metadata."))
    }
}
