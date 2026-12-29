import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `AgentConversationStore+Words.swift` | Settled exchanges leave their words to the transcript: a reply no line holds yet is written first, a row is named only where it is seen to say the same, and named words are read back from it; at launch the same pass finishes what a stop cut short |

extension AgentConversationRecord {
    var wordsMayLeave: Bool { agent.hasPrefix("peer:") && exchanges?.contains(where: \.wordsMayLeave) == true }
}

extension AgentConversationStore {
    func nameWords() async {
        do {
            let owing = try locked { rows, _ in rows.filter(\.wordsMayLeave) }
            guard !owing.isEmpty else { return }
            await Self.joinPendingReplyWrites()
            let identity = try AgentContactIdentity(dataRoot: root)
            for (agent, rows) in Dictionary(grouping: owing, by: \.agent) {
                do { try await nameWords(of: rows, owner: String(agent.dropFirst(5)), identity: identity) }
                catch { nativeLog("AgentConversationStore: what %@ and I said stays in its rows until the next save: %@", agent, error.localizedDescription) }
            }
        } catch { nativeLog("AgentConversationStore: settled words stay in their rows until the next save: %@", error.localizedDescription) }
    }

    private func nameWords(of owing: [AgentConversationRecord], owner: String, identity: AgentContactIdentity) async throws {
        let owed = owing.flatMap { row in (row.exchanges ?? []).filter(\.wordsMayLeave).map { (row: row, exchange: $0) } }
        func leaves(_ exchange: AgentConversationExchange, in lines: [ContactThread.Line]) -> Bool {
            var exchange = exchange
            exchange.name(in: lines)
            return exchange.words == .stay
        }
        func said() throws -> [ContactThread.Line] {
            let read = ContactTranscriptRead(root, doors: identity.doors), owners = identity.owners(owner)
            let newest = try ContactThread.newestLines(read: read, owners: owners, reaching: Set(owed.map(\.exchange.id)),
                transcripts: read.entries(owners, archives: false).map(\.file))
            guard owed.contains(where: { leaves($0.exchange, in: newest) }) else { return newest }
            return try ContactThread.mergedTranscript(read: read, owners: owners, transcripts: read.entries(owners, archives: true).map(\.file)).lines
        }
        var lines = try said()
        let missing = owed.filter { $0.exchange.isMissingItsReply(in: lines) }
        for (row, exchange) in missing {
            guard let text = exchange.reply else { continue }
            let frame = AgentContacts.savedReply(owner: owner, name: row.name, text: text)
            try await ContactThread.attempt(Self.reply(frame, to: exchange.id, in: row, at: exchange.settledAt ?? row.updatedAt, identity: identity),
                                            dataRoot: root)
        }
        if !missing.isEmpty { lines = try said() }
        try locked { rows, committed in
            let places = Dictionary(uniqueKeysWithValues: rows.indices.map { (rows[$0].id, $0) })
            for (row, exchange) in owed {
                guard let i = places[row.id], let j = rows[i].exchanges?.firstIndex(where: { $0.id == exchange.id }),
                      rows[i].exchanges?[j] == exchange else { continue }
                rows[i].exchanges?[j].name(in: lines)
            }
            try save(rows, committed: committed)
        }
    }

    static func reply(_ frame: FramedReply, to id: String, in row: AgentConversationRecord, receipt fields: [String: JSONValue]? = nil,
                      conversation: String? = nil, at: Date, identity: AgentContactIdentity) -> ContactThread.Entry {
        let fields = fields ?? (id == row.operationID ? row.receipt?.objectValue : nil) ?? [:]
        let replyID = "agent-conversation:" + id
        let steering: [String] = if case .array(let values)? = fields["reply_steered_by"] { values.compactMap(\.stringValue) } else { [] }
        let attribution = MessageAttribution.reply(from: fields["reply_from"]?.stringValue, through: String(row.agent.dropFirst(5)),
            conversationID: row.exchanges?.last { $0.id == id }?.protocolConversationID ?? conversation ?? row.conversationID,
            to: replyID, identity: identity)
        return .reply(owner: String(row.agent.dropFirst(5)), conversation: row.conversationID, frame: frame, replyID: replyID,
            at: at, from: fields["reply_from"]?.stringValue ?? row.agent, steeredBy: steering, attribution: attribution)
    }

    func withWords(_ exchanges: [AgentConversationExchange], agent: String) throws -> [AgentConversationExchange] {
        let sessions = Set(exchanges.flatMap { [$0.promptRow?.session, $0.replyRow?.session].compactMap(\.self) })
        guard !sessions.isEmpty, agent.hasPrefix("peer:") else { return exchanges }
        let archived = try ChatSessionRetention.archivedTranscripts(dataRoot: root)
        let files = try sessions.flatMap { try ChatSessionRetention.transcriptFiles(dataRoot: root, sessionId: $0, archived: archived) }
            .filter { FileManager.default.fileExists(atPath: $0.1.path) }
        let lines = try ContactThread.mergedLines(dataRoot: root, owner: String(agent.dropFirst(5)),
            identity: AgentContactIdentity(dataRoot: root), transcripts: files)
        let texts = Dictionary(lines.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return exchanges.map { exchange in
            var exchange = exchange
            if let row = exchange.promptRow, let line = texts[row.row], line.session == row.session { exchange.prompt = line.text }
            if let row = exchange.replyRow, exchange.reply == nil, let line = texts[row.row], line.session == row.session {
                exchange.reply = line.speech.value
            }
            return exchange
        }
    }
}
