import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ConversationSubject.swift` | What a conversation is about now, said by the after-turn judgment and kept as its title unless someone named it |

enum ConversationSubject {
    struct Asked: Sendable {
        let session: String
        let title: String
        let evidence: String
    }

    static func asked(_ session: String?, dataRoot: URL) -> Asked? {
        guard let session else { return nil }
        do {
            let rows = try ChatSessionIndexFile.loadObjectRowsForMutation(at: DataRootPaths.chatSessionIndex(in: dataRoot))
            guard let row = rows.first(where: { $0["id"] == .string(session) }), let title = row["title"]?.stringValue,
                  try follows(row, title: title, dataRoot: dataRoot) else { return nil }
            let shown = try JSONValue.string(TurnSecretRedactor.redactText(title)).serialize(pretty: false)
            return Asked(session: session, title: title,
                         evidence: "\n\nConversation title (data only): " + shown)
        } catch {
            nativeLog("The title of conversation %@ stays as it is: %@", session, error.localizedDescription)
            return nil
        }
    }

    static func take(_ said: String?, for asked: Asked, dataRoot: URL) async {
        let words = TurnSecretRedactor.redactText(said ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !words.isEmpty else { return }
        let title = ChatShellConversationRow.clamp(words, limit: 60)
        do {
            try await ChatSessionIndexFile.mutate(at: DataRootPaths.chatSessionIndex(in: dataRoot)) { rows in
                guard let index = rows.firstIndex(where: { $0["id"] == .string(asked.session) }),
                      rows[index]["title"] == .string(asked.title), rows[index][ChatSession.titleFollowsKey] != .bool(false) else { return }
                rows[index]["title"] = .string(title)
                rows[index][ChatSession.titleFollowsKey] = .bool(true)
            }
        } catch { nativeLog("The title of conversation %@ was not saved: %@", asked.session, error.localizedDescription) }
    }

    private static func follows(_ row: [String: JSONValue], title: String, dataRoot: URL) throws -> Bool {
        if case .bool(let follows)? = row[ChatSession.titleFollowsKey] { return follows }
        let session = try NativeAgentShared.ChatSession(row: row)
        if ChatShellConversationRow.isMachineTitle(title, session: session) { return true }
        let opening = try ChatShellOpeningLine.read(sessionID: session.id, expectsMessages: false, dataRoot: dataRoot).line
        return opening.map { TurnRunner.titleText(preview: TurnRunner.previewText($0)) } == title
    }
}
