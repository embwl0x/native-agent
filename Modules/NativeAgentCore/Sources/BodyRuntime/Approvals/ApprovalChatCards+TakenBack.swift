import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ApprovalChatCards+TakenBack.swift` | The rows that asked for a taken-back ask stop asking in each conversation that holds one |

extension ApprovalChatCards {
    static func takeBack(_ id: String, dataRoot: URL) async throws {
        let record = try await ApprovalInbox(root: dataRoot).get(id)
        guard record.takenBack else { return }
        var sessions = Set([record.chatOriginSessionId].compactMap { $0 })
        if let owed = try await ForPerson.at(dataRoot).matter(id)?.owes[Door.conversation("").key],
           let door = Door(address: owed.to), case .conversation(let mirror) = door { sessions.insert(mirror) }
        for session in sessions where NativeAgentChatSessionID.normalizedPathComponent(session) == session {
            let path = dataRoot.appendingPathComponent("chat/messages/\(session).jsonl")
            guard FileManager.default.fileExists(atPath: path.path) else { continue }
            let changed = try await DurableFiles.withFileLock(path) { () async throws -> Bool in
                let saved = try await StandingTranscripts.saved(at: path)
                var changes: [(over: HistoryChatMessage, now: [String: JSONValue])] = []
                for row in saved.rows where row.facts["kind"] == .string(ChatTranscriptToolMessageKind.approvalPending) {
                    var fields = try row.opened()
                    guard var metadata = fields["metadata"]?.objectValue, metadata["approvalId"] == .string(id) else { continue }
                    metadata["kind"] = .string(ChatTranscriptToolMessageKind.approvalTakenBack)
                    fields["metadata"] = .object(metadata)
                    changes.append((row, fields))
                }
                guard !changes.isEmpty else { return false }
                try await saved.note(changes)
                return true
            }
            if changed { await publishTranscriptChanges(sessionID: session, dataRoot: dataRoot) }
        }
    }
}
