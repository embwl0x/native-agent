import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AgentConversationHistoryView.swift` | `AgentConversationHistoryView` enum; `adding` |

enum AgentConversationHistoryView {
    static func take(_ result: JSONValue, turn: Turn) {
        var ids: [String] = [], timing: [String] = []
        func collect(_ value: JSONValue) {
            switch value {
            case .object(let fields):
                if let send = fields["send"]?.stringValue, fields["text"]?.stringValue != nil,
                   fields["from"] == .string("you") || fields["role"] == .string("assistant") { ids.append(send) }
                if fields["reason"] == .string("conversation_advanced"), fields["session_history"] == nil {
                    if let time = fields["prior_sent_at"]?.stringValue { timing.append(time) }
                    timing += fields["later_sent_at"]?.arrayValue?.compactMap(\.stringValue) ?? []
                }
                if let sections = fields["sections"]?.arrayValue {
                    var shown: [[JSONValue]: String] = [:]
                    for section in sections {
                        if let path = section.objectValue?["path"]?.arrayValue, let text = section.objectValue?["value"]?.stringValue {
                            shown[path] = text
                        }
                    }
                    for (path, text) in shown {
                        if path.last == .string("send") {
                            let row = Array(path.dropLast())
                            if shown[row + [.string("text")]] != nil,
                               shown[row + [.string("from")]] == "you" || shown[row + [.string("role")]] == "assistant" { ids.append(text) }
                        }
                        if path.last == .string("prior_sent_at") || path.dropLast().last == .string("later_sent_at") { timing.append(text) }
                    }
                }
                if fields["result_handle"] != nil, let content = fields["content"]?.stringValue,
                   let decoded = try? JSONValue.parse(Data(content.utf8)) { collect(decoded) }
                for child in fields.values { collect(child) }
            case .array(let values):
                for child in values { collect(child) }
            default: break
            }
        }
        collect(result)
        if !ids.isEmpty || !timing.isEmpty { turn.seeAgentExchanges(ids, timing: timing) }
    }

    static func adding(to presentation: JSONValue, agent: String, name: String,
                       before: String? = nil, exchange: String? = nil, offset: Int = 0, limit: Int = 8, dataRoot: URL,
                       peers: [AgentPeerContact]? = nil, startingWith unseen: [AgentConversationExchange] = []) -> JSONValue {
        guard case .object(var result) = presentation else { return presentation }
        if before != nil || exchange != nil {
            for key in ["reply", "reply_state", "reply_truncated", "artifacts", "parts", "evidence", "untrusted_remote_data"] { result.removeValue(
                forKey: key) }
            result["viewing"] = .string(
                "Conversation history. Each message keeps its own time and state.")
        }
        var metadata: [String: JSONValue] = [
            "coverage": .string("""
                Your one conversation with \(name), from its session: what you sent it from any chat, its replies, and the messages it started, \
                whichever door each came through.
                """),
            "order": .string("oldest_first"), "untrusted_remote_data": .bool(false)
        ]
        func unavailable(_ detail: String) -> JSONValue {
            metadata["status"] = .string("unavailable")
            metadata["detail"] = .string(detail)
            result["session_history"] = .object(metadata)
            if before != nil || exchange != nil {
                result["status"] = .string("unavailable")
                result["detail"] = .string(detail)
                result["effects"] = .string("none")
            }
            return .object(result)
        }
        let owner = agent.hasPrefix("peer:") ? String(agent.dropFirst(5)) : agent
        let contacts: [AgentPeerContact]
        do { contacts = try peers ?? AgentPeerStore(dataRoot: dataRoot).list() }
        catch {
            return unavailable("Contact identity could not be read: " + error.localizedDescription
                + ". Repair agents/peers.json; the conversation is preserved.")
        }
        let peers = contacts
        let transcript: ContactThread.Transcript
        do { transcript = try ContactThread.mergedTranscript(dataRoot: dataRoot, owner: owner, identity: AgentContactIdentity(contacts: peers)) }
        catch {
            return unavailable(
                "This conversation's session could not be read (\(error.localizedDescription)). The conversation is preserved; no message was repeated.")
        }
        let lines = transcript.lines
        let selected: ArraySlice<ContactThread.Line>
        if let send = unseen.first {
            let start = lines.firstIndex { $0.sendID == send.id }
                ?? lines.firstIndex { $0.at >= send.sentAt } ?? lines.endIndex
            selected = lines[start...].prefix(128)
            let committed = Set(lines.compactMap(\.sendID))
            let retainedSends: [JSONValue] = unseen.filter { !committed.contains($0.id) }.map { send in
                var retained: [String: JSONValue] = ["send": .string(send.id),
                    "at": .string(NativeTimestampFormat.fractionalZulu(send.sentAt)), "from": .string("you"), "state": .string(send.status)]
                if send.phase == "sending", !transcript.withheldSends.contains(nil), !transcript.withheldSends.contains(send.id),
                   let text = send.prompt {
                    retained["text"] = .string(String(text.prefix(800)))
                    if send.promptTruncated || text.count > 800 { retained["text_truncated"] = .bool(true) }
                }
                return .object(retained)
            }
            if !retainedSends.isEmpty { metadata["retained_sends"] = .array(retainedSends) }
            let answered = Set(lines.compactMap(\.answers))
            let heldAnswers: [JSONValue] = unseen.compactMap { send in
                guard !answered.contains(send.id), !transcript.withheldAnswers.contains(nil), !transcript.withheldAnswers.contains(send.id),
                      var answer = AgentConversationView.heldAnswer(send.id, agent: agent, dataRoot: dataRoot) else { return nil }
                answer["untrusted_remote_data"] = .bool(true)
                return .object(answer)
            }
            if !heldAnswers.isEmpty { metadata["held_answers"] = .array(heldAnswers) }
            metadata["messages_offset"] = .int(Int64(start))
            metadata["messages_total"] = .int(Int64(lines.count))
            if selected.endIndex < lines.endIndex {
                metadata["detail"] = .string("This view shows the first 128 messages from the send. Open the conversation for later messages.")
            }
        } else if let exchange {
            guard let index = lines.firstIndex(where: { $0.id == exchange }) else {
                return unavailable(
                    "That message was not found in this conversation's session. The conversation is preserved; no message was repeated.")
            }
            selected = lines[index...index]
            metadata["selected_message"] = .string(exchange)
            metadata["messages_total"] = .int(1)
            if index > 0 { metadata["earlier_before"] = .string(exchange) }
        } else {
            let end: Int
            if let before {
                guard let index = lines.firstIndex(where: { $0.id == before }) else {
                    return unavailable("This earlier-page boundary was not found in the session. Return to recent messages; no message was repeated.")
                }
                end = index
            } else { end = lines.count }
            let start = max(0, end - min(128, max(1, limit)))
            selected = lines[start..<end]
            metadata["messages_offset"] = .int(Int64(start))
            metadata["messages_total"] = .int(Int64(lines.count))
            if start > 0 { metadata["earlier_before"] = .string(lines[start].id) }
        }
        if lines.isEmpty, unseen.isEmpty {
            metadata["detail"] = .string("The saved session read returned no messages; this does not prove that no earlier conversation exists.")
        }
        let sends: Result<[String: AgentConversationExchange], Error> = Result {
            Dictionary(try AgentConversationStore(dataRoot: dataRoot).records(reconcilingApprovals: unseen.isEmpty)
                .flatMap { ($0.exchanges ?? []) + ($0.releasing ?? []) }.map { ($0.id, $0) },
                       uniquingKeysWith: { first, _ in first })
        }
        var names = Dictionary(uniqueKeysWithValues: peers.map { ("peer:" + $0.id, $0.name) })
        for line in selected {
            if let source = line.source { names[source] = names[PeerTrust.principal(source, dataRoot: dataRoot, peers: peers)] ?? source }
        }
        var untrusted = metadata["held_answers"] != nil
        let projected = ContactThread.project(selected, person: "the user, from the contact's thread", names: names)
        let trust = PeerTrust.read(projected.flatMap(\.speakers), dataRoot: dataRoot, peers: peers)
        var page: String?
        if let exchange {
            guard projected.count == 1, let line = projected.first, line.id == exchange else {
                return unavailable("The selected message could not be read from this conversation.")
            }
            let bytes = line.text.utf8
            guard offset >= 0, offset < bytes.count || offset == 0 else {
                return unavailable("The offset is past this message. Read it again without offset.")
            }
            let start = bytes.index(bytes.startIndex, offsetBy: offset)
            guard start == bytes.endIndex || bytes[start] & 0xc0 != 0x80 else {
                return unavailable("The offset splits a UTF-8 character. Use the offset from next_call.")
            }
            var end = bytes.index(start, offsetBy: 256 * 1024, limitedBy: bytes.endIndex) ?? bytes.endIndex
            while end != bytes.endIndex, bytes[end] & 0xc0 == 0x80 { bytes.formIndex(before: &end) }
            page = String(decoding: bytes[start..<end], as: UTF8.self)
            if offset > 0 || end != bytes.endIndex {
                metadata["offset"] = .int(Int64(offset))
                metadata["unit"] = .string("bytes")
                metadata["total_bytes"] = .int(Int64(bytes.count))
                metadata["has_more"] = .bool(end != bytes.endIndex)
            }
            if end != bytes.endIndex {
                let next = bytes.distance(from: bytes.startIndex, to: end)
                result["next_call"] = .object(["tool": .string("app"), "input": .object([
                    "action": .string("agent.read"), "args": .object(["agent": .string(agent),
                        "history_exchange": .string(exchange), "offset": .int(Int64(next))])])])
            }
        }
        let messages: [JSONValue] = projected.map { line in
            var value: [String: JSONValue] = [
                "message": .string(line.id), "at": .string(NativeTimestampFormat.fractionalZulu(line.at)),
                "from": .string(line.speaker),
                "text": .string(page ?? String(line.text.prefix(800)))
            ]
            if line.role == "assistant" {
                value["based_on"] = ConversationReader.basedOn(line.metadata, dataRoot: dataRoot)
            }
            if page == nil, line.text.count > 800 {
                value["text_truncated"] = .bool(true)
                value["whole_text_chars"] = .int(Int64(line.text.count))
                value["read_whole"] = .object(["tool": .string("app"), "input": .object(["action": .string("agent.read"),
                    "args": .object(["agent": .string(agent), "history_exchange": .string(line.id)])])])
            }
            if let door = line.door { value["door"] = .string(door) }
            if let id = line.sendID {
                value["send"] = .string(id)
                switch sends {
                case .success(let ledger):
                    value["state"] = .string(ledger[id]?.status ?? line.sendState
                        ?? "state unavailable: this send is older than its conversation's send ledger and its row kept no state")
                case .failure(let error):
                    value["state"] = .string(line.sendState ?? "state unavailable: \(error.localizedDescription)")
                }
            }
            if let answers = line.answers { value["answers_send"] = .string(answers) }
            else if !line.mine { value["started_by"] = .string(name) }
            let speakers = line.speakers
            if !speakers.isEmpty {
                let principals = speakers.map { trust.principal($0) }
                let trusted = principals.allSatisfy { trust.ownerTrusts($0) }
                if !line.mine { value["agent_id"] = .string(principals[0]) }
                value["untrusted_remote_data"] = .bool(true)
                value["trusted"] = .bool(trusted)
                untrusted = true
            }
            return .object(value)
        }
        metadata["messages"] = .array(messages)
        metadata["untrusted_remote_data"] = .bool(untrusted)
        result["session_history"] = .object(metadata)
        return .object(result)
    }
}
