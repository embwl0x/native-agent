import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `AgentConversationSession+Address.swift` | Resolve a saved message, send, return or record before a read or wait, across conversations and archived holds, without changing what can be sent or stopped. |

extension AgentConversationSession {
    private struct Address: Hashable {
        let agent: String
        let send: String
    }

    static func readAddress(_ input: [String: JSONValue], root: URL) throws -> [String: JSONValue] {
        guard input["job"]?.nonblankString == nil, input["await_jobs"]?.arrayValue == nil else { return input }
        let agent = input["agent"]?.nonblankString
        let keys = agent == nil ? ["exchange", "message_id", "task_id", "cursor", "conversation_id", "conversation"] : ["exchange"]
        guard let key = keys.first(where: { input[$0]?.nonblankString != nil }), let given = input[key]?.nonblankString else { return input }
        var args = input
        var id = given
        let happening = Happening.id(once: "")
        if id.hasPrefix(happening) { id.removeFirst(happening.count) }
        let job = ["job-", "job:", "q.", "r."].contains { id.hasPrefix($0) }
        if job {
            guard input["conversation"]?.nonblankString == nil, input["conversation_id"]?.nonblankString == nil || key == "conversation_id" else {
                throw ToolFailureError("Read a job by its id alone.", effects: .none)
            }
            args[key] = nil
            args["job"] = .string(id)
            return args
        }
        let prefixes = ["agent-conversation:", "reply:", "held:", "send:", "conversation:",
                        AgentConversationStore.deliveredOnce, AgentConversationStore.notSentOnce, HeldSends.silenceOnce]
        if let prefix = prefixes.first(where: { id.hasPrefix($0) }) { id.removeFirst(prefix.count) }
        guard !id.isEmpty else { throw ToolFailureError("Give the id after the prefix.", argumentPath: key, effects: .none) }
        let original = id
        if UUID(uuidString: id) != nil { id = id.lowercased() }
        let store = AgentConversationStore(dataRoot: root)
        let held = store.held
        let label = input["conversation"]?.nonblankString
        let named = held.read(id)
        let earlier = agent == nil ? [:] : try AgentContactIdentity(dataRoot: root).earlierTranscripts
        func asks(_ contact: String) -> Bool { agent == nil || agent == contact || agent == earlier[contact] }
        if let contact = named.sent?.contact, key == "exchange" {
            guard asks(contact) else {
                throw ToolFailureError("That contact does not hold this send. Read it by id alone.", argumentPath: "agent", effects: .none)
            }
            args["agent"] = .string(contact)
            args["exchange"] = .string(id)
            return args
        }
        let rows = try store.records(reconcilingApprovals: false).filter { asks($0.agent) }
        let records = rows.filter { $0.id == id || $0.conversationID == original || threadID($0) == id }
        if records.count == 1, let row = records.first, !row.containsExchange(id) || key == "conversation_id" || key == "conversation" {
            args[key] = nil
            args["agent"] = .string(row.agent)
            args["conversation"] = .string(row.id)
            return args
        }
        if key == "conversation_id" { return args }
        if key == "conversation" {
            let named = AgentConversationStore.matching(given, in: rows)
            if Set(named.map(\.agent)).count == 1, let contact = named.first?.agent { args["agent"] = .string(contact) }
            return args
        }
        var exact = Set<Address>(), prefixesFound = Set<Address>()
        func add(_ contact: String, _ send: String, _ aliases: [String?] = []) {
            guard asks(contact) else { return }
            let address = Address(agent: contact, send: send)
            if send == id || send == original || aliases.contains(id) || aliases.contains(original) { exact.insert(address) }
            else if id.count >= 8, send.hasPrefix(id) || aliases.contains(where: { $0?.hasPrefix(id) == true }) {
                prefixesFound.insert(address)
            }
        }
        if let contact = named.sent?.contact { add(contact, id) }
        for row in AgentConversationStore.matching(label, in: rows) {
            for send in row.exchanges ?? [] {
                add(row.agent, send.id, [send.messageID, send.taskID, send.personMessageID, send.replyEvidenceID, send.approvalId,
                    send.resultID?.uuidString.lowercased(), send.promptRow?.row, send.replyRow?.row])
            }
            for queued in row.queued ?? [] { add(row.agent, queued.id, [queued.personMessageID]) }
            if row.containsExchange(row.operationID) {
                add(row.agent, row.operationID, [row.readInput?["message_id"]?.nonblankString, row.readInput?["task_id"]?.nonblankString])
            }
        }
        if exact.isEmpty, id.count >= 8, id.count < 36 {
            for record in try held.matching(id) {
                if let contact = record.sent?.contact { add(contact, record.id) }
            }
        }
        if exact.isEmpty, prefixesFound.isEmpty, let saved = try AgentMessageStanding.recorded(id, root: root) {
            add(saved.agent, id)
        }
        if exact.isEmpty, prefixesFound.isEmpty {
            let jobs = try AgentJobStore(dataRoot: root).jobs().filter { $0.namesReading(id) && (agent == nil || agent == $0.agent) }
            if !jobs.isEmpty {
                args[key] = nil
                args["job"] = .string(id)
                return args
            }
            for record in try held.answering(id) {
                if let contact = record.sent?.contact { add(contact, record.id, [record.answered?.by, record.sent?.task]) }
            }
            if exact.isEmpty {
                let peers = try AgentPeerStore(dataRoot: root).list()
                let files = try ChatSessionRetention.transcriptFiles(dataRoot: root, prefix: ChatSessionRetention.contactPrefix,
                    archived: ChatSessionRetention.archivedTranscripts(dataRoot: root))
                for peer in peers where agent == nil || agent == "peer:" + peer.id {
                    let prefix = ContactThread.prefix(owner: peer.id)
                    for (session, file) in files where session.hasPrefix(prefix) {
                        try Task.checkCancellation()
                        for saved in try StandingTranscripts.lines(session, at: file, newest: nil) where saved.closed {
                            guard let line = saved.row?.row.line, !line.id.isEmpty, line.role == "user" || line.role == "assistant" else { continue }
                            let aliases: [String?] = [line.id, ContactThread.Line.original(line.id), line.metadata["personMessageID"]?.stringValue]
                            add("peer:" + peer.id, line.sendID ?? line.answers ?? line.id, aliases)
                        }
                    }
                }
            }
        }
        let matches = exact.isEmpty ? prefixesFound : exact
        guard matches.count <= 1 else {
            throw ToolFailureError("Several messages match. Use a full exchange id and its contact.", argumentPath: key, effects: .none)
        }
        guard let address = matches.first else {
            if let issue = named.unreadable, !named.missing { throw AgentConversationStore.Failure(message: issue) }
            if agent != nil { return args }
            throw ToolFailureError("No saved message, exchange or job matches \(given). Nothing was sent.", argumentPath: key, effects: .none)
        }
        args[key] = nil
        args["agent"] = .string(address.agent)
        args[key == "cursor" ? "cursor" : "exchange"] = .string(address.send)
        return args
    }
}
