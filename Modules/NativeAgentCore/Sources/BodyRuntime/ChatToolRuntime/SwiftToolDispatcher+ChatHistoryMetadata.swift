import MindCore
import Foundation
import SenseCore
import NativeAgentCore
import PersistenceCore
// Blueprint: | `SwiftToolDispatcher+ChatHistoryMetadata.swift` | Session metadata and receipt coverage |

extension SwiftToolDispatcher {
    static let toolReceiptCoverage = """
        Historical persisted receipt, potentially redacted or truncated; not the full original result or a fresh source read. Paging expands \
        only the retained receipt.
        """

    func readChatHistorySessionMetadata() throws -> [String: ChatHistorySessionMetadata] {
        let path = dataRoot
            .appendingPathComponent("chat", isDirectory: true)
            .appendingPathComponent("sessions.json")
        let rows = try ChatSessionIndexFile.loadObjectRowsForMutation(at: path)
        var out: [String: ChatHistorySessionMetadata] = [:]
        for row in rows {
            let obj = row
            guard let id = obj["id"]?.stringValue,
                  !id.isEmpty else {
                throw ToolFailureError("A chat session index row has no valid id.", effects: .none,
                    owner: path.path, instruction: "Repair the saved session index row before searching history.")
            }
            out[id] = ChatHistorySessionMetadata(
                title: obj["title"]?.stringValue,
                createdAt: obj["createdAt"]?.stringValue ?? obj["created_at"]?.stringValue
            )
        }
        return out
    }

    func validatedChatSessionId(_ sessionId: String) throws -> String {
        guard let safeSessionId = NativeAgentChatSessionID.normalizedPathComponent(sessionId) else {
            throw AutonomyGateError.toolDenied(
                reason: "SwiftToolDispatcher: invalid chat session id '\(sessionId)'"
            )
        }
        return safeSessionId
    }
}
