import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `AgentConversationView.swift` | Retained send evidence, live progress, queues and conversation presentation. |

public enum AgentConversationView {
    public static func dotReply(_ receipt: JSONValue, sentAt: Date?, available: Bool) -> JSONValue {
        guard sentAt != nil, available, case .object(var fields) = receipt else { return receipt }
        fields["status"] = .string("waiting")
        return .object(fields)
    }

    static func queueProjection(_ row: AgentConversationRecord?) -> JSONValue? {
        guard let row, let queued = row.queued, !queued.isEmpty else { return nil }
        return .array(queued.compactMap { item -> JSONValue? in
            let going = item.id == row.queueReservation
            let refused = item.notSentReason != nil
            var entry = AgentThread.Queued(id: item.id, text: AgentScreen.clip(item.text, 400),
                state: item.held == DataRootLife.stoppedReason ? "stopped" : refused ? "not_sent"
                    : item.waitingForMac == true ? "held" : going ? "sending" : "queued",
                detail: item.held ?? (going ? "Going now: the reply ahead of it has settled." : "Goes by itself when the reply ahead of it settles."),
                queuedAt: NativeTimestampFormat.plainZulu(item.queuedAt), byPerson: item.byPerson == true)
            if refused { (entry.terminal, entry.sent) = (true, false) }
            return try? .object(entry.fields())
        })
    }

    static func withQueue(_ result: JSONValue, row: AgentConversationRecord?) -> JSONValue {
        guard let queued = queueProjection(row), case .object(var fields) = result else { return result }
        fields["queued"] = queued
        return .object(fields)
    }

    static func compact(_ result: JSONValue, row: AgentConversationRecord?) -> JSONValue {
        guard let row, case .object(var fields) = result else { return result }
        let thread = AgentSent.Thread(conversation: row.label, exchanges: row.exchanges?.count ?? 0, state: row.phase,
                                      threadID: AgentConversationSession.threadID(row),
                                      waitOn: fields["reply"] == nil && row.awaitsReply ? row.operationID : nil)
        fields["thread"] = (try? thread.fields()).map(JSONValue.object)
        return .object(fields)
    }

    private static func heldAnswer(_ row: AgentConversationRecord, dataRoot: URL) -> [String: JSONValue]? {
        let send = row.operationID
        let record = HeldSends(dataRoot: dataRoot).read(send)
        guard record.answerID(for: row.agent, row: row.id) != nil, let answer = record.answered, let text = answer.text else { return nil }
        var fields: [String: JSONValue] = ["reply": .string(text), "status": .string("answered"), "held_answer": .string(send)]
        fields["reply_from"] = answer.from.map(JSONValue.string)
        if record.delivered != nil { fields["held_answer_delivered"] = .bool(true) }
        return fields
    }

    static func awaiting(_ row: AgentConversationRecord, dataRoot: URL) -> JSONValue? {
        let sends = HeldSends(dataRoot: dataRoot)
        let owed: [HeldSend]
        do { owed = try sends.awaiting(row: row.id) }
        catch {
            return .object(["status": .string("unavailable"),
                "detail": .string("What this conversation still awaits cannot be read: " + error.localizedDescription)])
        }
        guard !owed.isEmpty else { return nil }
        return .array(owed.map { record in
            var item: [String: JSONValue] = ["exchange": .string(record.id),
                "read_with": MessageFacts.locator("agent.read", ["agent": .string(row.agent), "exchange": .string(record.id)])]
            item["sent_at"] = record.sent.map { JSONValue.string(NativeTimestampFormat.fractionalZulu($0.at)) }
            if let exchange = row.exchanges?.first(where: { $0.id == record.id }) {
                let current = AgentMessageStanding.of(exchange, in: row, contact: row.name, answered: false)
                item["standing"] = .string(current.word)
            } else if row.acceptedHeldSend(record.id) { item["standing"] = .string("Heard") }
            item["delivered_at"] = row.reachedAt(record.id).map { .string(NativeTimestampFormat.fractionalZulu($0)) }
            item["you_asked"] = sends.asked(record).map { JSONValue.string(String($0.prefix(80))) }
            return .object(item)
        })
    }

    private static func answered(_ row: AgentConversationRecord, dataRoot: URL) -> AgentConversationRecord {
        guard AgentConversationSession.heldSend(row), let answer = heldAnswer(row, dataRoot: dataRoot),
              case .object(var fields)? = row.receipt else { return row }
        var row = row
        fields["reply_from"] = answer["reply_from"]
        fields.merge(answer) { _, answer in answer }
        row.receipt = .object(fields)
        if let i = row.exchanges?.lastIndex(where: { $0.id == row.operationID }) { row.exchanges?[i].reply = answer["reply"]?.stringValue }
        return row
    }

    package static func view(_ row: AgentConversationRecord, dataRoot: URL) -> JSONValue {
        let row = answered(row, dataRoot: dataRoot)
        let receipt = row.sendReceipt ?? .object(["status": .string("unknown")])
        guard case .object = receipt else { return receipt }
        let peer: AgentPeerContact?
        do { peer = try AgentPeerStore(dataRoot: dataRoot).list().first { "peer:" + $0.id == row.agent } }
        catch {
            var fields = unreadableIdentity(error)
            fields["retained_send"] = receipt
            if row.exchanges?.contains(where: { $0.id == row.operationID }) == true {
                addMessageFacts(to: &fields, row: row, id: row.operationID, dataRoot: dataRoot)
            }
            return .object(fields)
        }
        guard case .object(var shown) = withLive(conversationPresentation(row, transport: peer?.transport), row: row, dataRoot: dataRoot) else {
            return receipt
        }
        if row.exchanges?.contains(where: { $0.id == row.operationID }) == true {
            addMessageFacts(to: &shown, row: row, id: row.operationID, dataRoot: dataRoot)
        }
        if shown["untrusted_remote_data"] != nil { shown["trusted"] = .bool(PeerTrust.ownerTrusts(row.agent, dataRoot: dataRoot)) }
        if shown["can_reply"] == .bool(true), let presence = peer.flatMap(AgentContactHealth.checkIn) {
            shown["can_reply_detail"] = .string(presence.detail)
        }
        shown["thread_id"] = AgentConversationSession.threadID(row).map(JSONValue.string)
        return .object(shown)
    }

    private static func unreadableIdentity(_ error: Error) -> [String: JSONValue] {
        ["status": .string("unavailable"), "detail": .string("Contact identity could not be read: " + error.localizedDescription),
         "effects": .string("none"),
         "remedy": Repair.remedy(owner: "agents/peers.json", nextCall: nil,
                                 tap: "Repair the contact address book before resolving this conversation.")]
    }

    static func storyHead(_ row: AgentConversationRecord, peer: AgentPeerContact?, dataRoot: URL) -> [String: JSONValue] {
        var head = presented(row, transport: peer?.transport)?.head ?? ["agent": .string(row.name), "agent_id": .string(row.agent),
            "conversation": .string(row.label), "state": .string(row.phase)]
        head["status"] = .string("read")
        if case .object(let live) = withLive(.object(head), row: row, dataRoot: dataRoot) { head = live }
        if head["can_reply"] == .bool(true), let presence = peer.flatMap(AgentContactHealth.checkIn) {
            head["can_reply_detail"] = .string(presence.detail)
        }
        head["thread_id"] = AgentConversationSession.threadID(row).map(JSONValue.string)
        head["awaiting"] = awaiting(row, dataRoot: dataRoot)
        head["execution"] = .string("executed")
        head["effect"] = .string("none")
        return head
    }

    static func detailed(_ row: AgentConversationRecord, dataRoot: URL) -> JSONValue {
        let row = answered(row, dataRoot: dataRoot)
        let peer: AgentPeerContact?
        do { peer = try AgentPeerStore(dataRoot: dataRoot).list().first { "peer:" + $0.id == row.agent } }
        catch { return .object(unreadableIdentity(error)) }
        let receipt = row.sendReceipt ?? .object(["status": .string("unknown")])
        var fields = storyHead(row, peer: peer, dataRoot: dataRoot)
        fields["receipt"] = receipt
        if receipt.objectValue?["untrusted_remote_data"] == .bool(true) {
            fields["untrusted_remote_data"] = .bool(true)
            fields["trusted"] = .bool(PeerTrust.ownerTrusts(row.agent, dataRoot: dataRoot))
        }
        if row.exchanges?.contains(where: { $0.id == row.operationID }) == true {
            addMessageFacts(to: &fields, row: row, id: row.operationID, dataRoot: dataRoot)
        }
        return .object(fields)
    }

    static func sendFacts(_ row: AgentConversationRecord, transport: AgentPeerTransport?) -> [String: JSONValue] {
        guard let shown = presented(row, transport: transport) else { return [:] }
        var facts = shown.said.filter { ["artifacts", "parts", "attribution", "unverified_reply", "source_availability", "read_error",
                                         "retention_error"].contains($0.key) }
        for key in ["reason", "error", "execution_error", "remedy", "needs_input", "needs_authentication", "safe_to_resend", "delivery",
                    "delivered_at", "healed", "repair"] { facts[key] = shown.send[key] }
        if shown.said["reply"] == nil { facts["detail"] = shown.send["detail"] }
        return facts
    }

    static func withLive(_ result: JSONValue, row: AgentConversationRecord?, dataRoot: URL) -> JSONValue {
        guard let row, case .object(var fields) = result else { return result }
        guard let live = AgentConversationLives(root: dataRoot).current(for: row),
              case .object(var projection) = live.projection(name: row.name) else { return result }
        if row.agent.hasPrefix("peer:"), projection["partial_text"] != nil { projection["untrusted_remote_data"] = .bool(true) }
        fields["live"] = .object(projection)
        return .object(fields)
    }

    package static func conversationPresentation(_ row: AgentConversationRecord, transport: AgentPeerTransport? = nil) -> JSONValue {
        guard let shown = presented(row, transport: transport) else { return row.receipt ?? .null }
        var fields = shown.head.merging(shown.said) { $1 }.merging(shown.send) { $1 }
        fields["evidence"] = .string("Latest saved result. Check claims separately.")
        return .object(fields)
    }

    private static func presented(_ row: AgentConversationRecord, transport: AgentPeerTransport?)
        -> (head: [String: JSONValue], said: [String: JSONValue], send: [String: JSONValue])? {
        guard case .object(let value) = row.receipt ?? .object([:]) else { return nil }
        let status = row.sendStatus
        let deadThread = (value["reason"]?.nonblankString ?? value["execution_error"]?.nonblankString) == "continuation_unavailable"
        let sent = value["sent"]
        let unsafeResend = sent == .bool(false) && value["safe_to_resend"] == .bool(false)
        var canReply = !["sending", "waiting"].contains(row.phase)
        var replyDetail: String?
        if row.queued?.contains(where: { $0.waitingForMac == true }) == true {
            canReply = false
            replyDetail = "Waiting for the Mac to be free; the held message will go then. A new message queues behind it."
        } else if ["sending", "waiting"].contains(row.phase), !canReply {
            replyDetail = "After \(row.name) answers the message in progress; a message sent now waits in the queue and goes by itself then."
        } else if row.phase == "attention", deadThread {
            canReply = false
            replyDetail = "In a new conversation only (new_conversation: true): the \(row.name) session behind “\(row.label)” no longer exists."
        } else if row.phase == "attention", AgentConversationRecord.approvalWaits(status), AgentConversationSession.unsettledAttention(row) {
            canReply = false
            replyDetail = "After the user decides on the approval for the previous message; a message sent now waits in the queue and goes by itself then."
        } else if AgentConversationSession.unsettledAttention(row) {
            canReply = false
            replyDetail = """
                After the previous message's outcome is known (it may still be running) or agent_cancel releases it; a message sent now waits in \
                the queue and goes by itself then.
                """
        } else if row.phase == "attention", sent == .bool(false) {
            replyDetail = unsafeResend ? value["detail"]?.stringValue
                : "The last message did not go out (\(status)); a new message tries \(row.name) again."
        }
        var result: [String: JSONValue] = ["agent": .string(row.name), "agent_id": .string(row.agent),
            "conversation": .string(row.label), "state": .string(row.phase),
            "can_reply": .bool(canReply), "status": .string(status),
            "inspect_receipt": .object(["tool": .string("agent_read"), "input": .object([
                "agent": .string(row.name), "conversation": .string(row.label), "details": .bool(true)])])]
        var lastSend: [String: JSONValue] = ["status": .string(status)]
        if let replyDetail { result["can_reply_detail"] = .string(replyDetail) }
        if canReply {
            result["reply_with"] = .object(["tool": .string("agent_message"), "input": .object([
                "agent": .string(row.name), "conversation": .string(row.label), "text": .string("<your next message>")])])
        }
        if let conversation = row.conversationID, conversation != row.label, !row.agent.hasPrefix("bot:") {
            result[transport == .desktopChat ? "app_chat_title" : "conversation_id"] = .string(conversation)
        }
        if AgentConversationSession.backgroundSend(row) {
            result["state"] = .string("working")
            result["conversation_id"] = row.conversationID.map(JSONValue.string) ?? .null
        }
        if let current = row.exchanges?.last(where: { $0.id == row.operationID }) {
            lastSend.merge(current.timing) { _, timing in timing }
            lastSend["delivered_at"] = AgentConversationDelivery.deliveredAt(current, in: row).map(JSONValue.string)
        }
        var said: [String: JSONValue] = [:]
        let answer = AgentConversationExchange.answer(value)
        if let text = answer.text { said["reply"] = .string(text) }
        for key in ["untrusted_remote_data", "source_availability", "read_error", "retention_error", "reply_truncated", "reply_location",
            "receipt_truncated", "artifacts", "parts", "has_more", "read_with", "attribution", "messages", "held_answer", "held_answer_delivered",
            "unverified_reply", "coverage"] {
            if let field = value[key] { said[key] = field }
        }
        if answer.truncated { said["reply_truncated"] = .bool(true) }
        for key in ["reply_state", "safe_to_resend", "automatic_resend", "read", "execution", "completed", "terminal", "needs_input",
            "needs_authentication", "sent", "delivery", "effects", "argument_path", "accepted", "reason", "error", "execution_error", "healed",
                "repair", "remedy", "body_item", "delivered", "delivered_at"] {
            if let field = value[key] { lastSend[key] = field }
        }
        if row.phase != "sending", row.sendFailed { lastSend["delivery"] = .string("failed") }
        if let detail = value["detail"] { lastSend["detail"] = detail }
        if row.phase == "waiting" {
            let automatic = row.automaticRead || row.readInput != nil
            lastSend["detail"] = .string(transport == .desktop
                ? """
                    \(row.name) is answering in its own chat; the answer is read from there and lands on this exchange by itself.
                    """
                : AgentConversationSession.backgroundSend(row)
                ? value["delivery"] == .string("unconfirmed")
                    ? """
                        The connection or send is still running; delivery to \(row.name) is unconfirmed. This operation will bring its outcome \
                        here; do not resend this message.
                        """
                    : """
                        \(row.name) is working on it. Its reply comes to you as a turn by itself when it lands (wait on this conversation returns \
                        it instead).
                        """
                : automatic
                ? "Waiting for \(row.name). NativeAgent will bring the answer back; no repeated checks or resend needed."
                : "Waiting for \(row.name)'s configured return connection. Do not resend this message.")
        } else if row.phase == "sending" {
            lastSend["detail"] = .string("The previous send has not settled. It may have been interrupted; no message has been resent.")
        }
        if row.phase == "attention", !unsafeResend, let detail = row.deliveryState { lastSend["detail"] = .string(detail) }
        if row.phase == "attention", deadThread {
            lastSend["detail"] = .string("""
                “\(row.label)” points at a \(row.name) conversation whose session no longer exists, so no work started and nothing was sent on. \
                Start a new conversation (new_conversation: true) to ask again.
                """)
        }
        if row.phase == "sending" {
            for key in ["reply", "reply_truncated", "artifacts", "parts"] { said.removeValue(forKey: key) }
            for key in ["completed", "terminal", "sent"] { lastSend.removeValue(forKey: key) }
            result["status"] = .string("sending")
            lastSend["status"] = .string("sending")
            lastSend["reply_state"] = .string("no_reply_observed")
        }
        if let stop = row.stop, stop.operationID == row.operationID,
           stop.state != "cannot_stop" || ["sending", "waiting"].contains(row.phase) {
            result["stop"] = .object(["state": .string(stop.state), "detail": .string(stop.detail),
                                      "at": .string(NativeTimestampFormat.plainZulu(stop.at))])
            if stop.state == "stopped" {
                result["status"] = .string("cancelled")
                lastSend["status"] = .string("cancelled")
                if !unsafeResend { lastSend["detail"] = .string(stop.detail) }
            }
        }
        if let queued = queueProjection(row) { result["queued"] = queued }
        if ["sending", "waiting"].contains(row.phase), case .string(let detail)? = lastSend["detail"] {
            let cancel = [.desktop, .desktopChat].contains(transport) ? "."
                : transport == .grokBot ? "; agent_cancel stops waiting on it." : "; agent_cancel stops it."
            lastSend["detail"] = .string(detail + " A follow-up queues behind it" + cancel)
        }
        return (result, said, lastSend)
    }

    static func reply(_ row: [String: JSONValue]) -> String? {
        row["reply"]?.nonblankString ?? row["answer"]?.nonblankString ?? row["findings"]?.nonblankString
    }

    public static func read(_ receipt: JSONValue, agent: String, input: [String: JSONValue]) -> JSONValue {
        guard input["details"] != .bool(true), case .object(let raw) = receipt, raw["exchanges"] == nil, raw["tasks"] == nil,
              raw["status"] != .string("requires_interaction"), raw["error"] == nil,
              agent.hasPrefix("bot:") || agent.hasPrefix("peer:") else { return receipt }
        let listed = raw["entries"]?.arrayValue?.compactMap(\.objectValue)
        let rows = listed ?? [raw]
        var page = SessionStory.Page(room: .open, limit: max(1, rows.count))
        for row in rows { _ = page.take(exchange(row, agent: agent, headline: listed != nil)) }
        let next = raw["next_cursor"]?.nonblankString
        var result: [String: JSONValue] = ["agent": .string(agent), "status": raw["status"] ?? .string("ok")]
        result.merge(StoryPage(exchanges: page.rows, clipped: page.clipped, nextCursor: next).told) { $1 }
        for key in ["source_availability", "has_more", "next_offset", "coverage", "conversation_id", "completed", "terminal", "steered_by",
                    "untrusted_remote_data", "detail", "reason", "remedy"] {
            if let value = raw[key] { result[key] = value }
        }
        var exact = input.filter { !["session_id", "__session_id", "details"].contains($0.key) }
        exact["agent"] = .string(agent)
        var detail = exact; detail["details"] = .bool(true)
        result["inspect_receipt"] = call("agent_read", detail)
        if raw["has_more"] == .bool(true), next == nil, let offset = raw["next_offset"], offset != .null {
            var more = exact; more["offset"] = offset
            result["read_more"] = call("agent_read", more)
        }
        if rows.isEmpty { result["summary"] = .string("No reply is present in this returned page; this does not prove no work occurred.") }
        return .object(result)
    }

    private static func exchange(_ row: [String: JSONValue], agent: String, headline: Bool) -> SessionStory.Exchange {
        let evidence = row["remote_evidence"]?.objectValue ?? row
        let conversation = agent.hasPrefix("bot:") ? agent : row["conversation_id"]?.nonblankString
        let message = row["matched_message_id"]?.nonblankString ?? row["message_id"]?.nonblankString ?? row["id"]?.nonblankString
        let task = row["task_id"]?.nonblankString
        let state = evidence["original_status"] ?? row["run_status"] ?? row["status"] ?? row["state"]
        var told = SessionStory.Exchange()
        told.at = ["created_at", "run_at", "sent_at"].lazy.compactMap { row[$0]?.nonblankString }.first
        if let ask = row["request_text_head"]?.nonblankString ?? row["prompt"]?.nonblankString {
            told.asked = SessionWords(said: ask)
            told.by = "you"
        }
        if !headline { told.answer = (reply(row) ?? reply(evidence)).map { Told($0) } }
        told.why = row["execution_error"]?.nonblankString.map { Told($0) }
        told.seconds = SessionStory.since(told.at, row["completed_at"]?.nonblankString)
        told.ended = ended(state?.nonblankString ?? "", in: row,
                           answered: told.answer != nil)
        func said(_ value: JSONValue?) -> JSONValue? { value == .null ? nil : value }
        var facts = SessionExchange()
        if headline { facts.headline = row["headline"]?.stringValue }
        facts.topicSlug = row["topic_slug"]?.stringValue
        facts.completedAt = row["completed_at"]?.stringValue
        facts.deliveryOutcome = row["delivery_outcome"]?.stringValue
        facts.recoveryNote = row["recovery_note"]?.stringValue
        facts.needsInput = row["needs_input"]?.boolValue
        facts.needsAuthentication = row["needs_authentication"]?.boolValue
        facts.artifacts = said(row["artifacts"])
        facts.parts = said(row["parts"])
        facts.replyState = row["reply_state"]?.stringValue
        facts.offset = evidence["offset"]?.exactIntegerValue
        facts.hasMore = evidence["has_more"]?.boolValue
        facts.nextOffset = evidence["next_offset"]?.exactIntegerValue
        facts.coverage = said(evidence["coverage"])
        facts.originalOutcome = said(evidence["original_outcome"])
        facts.untrustedRemoteData = evidence["untrusted_remote_data"]?.boolValue
        facts.steeredBy = evidence["steered_by"]?.arrayValue?.compactMap(\.stringValue)
        facts.state = state?.stringValue
        (facts.messageID, facts.conversationID, facts.taskID) = (message, conversation, task)
        if let locator = AgentConversationRouting.readLocator(agent: agent, message: message.map(JSONValue.string),
                                                              conversation: conversation.map(JSONValue.string), task: task.map(JSONValue.string)) {
            facts.readWith = locator
        }
        if let conversation {
            var target: [String: JSONValue] = ["agent": .string(agent), "conversation_id": .string(conversation),
                                               "text": .string("<your next message>")]
            if row["needs_input"] == .bool(true), let task { target["task_id"] = .string(task) }
            facts.replyWith = call("agent_message", target)
        } else {
            facts.continuation = "The source did not retain a conversation handle. Do not silently start a new conversation."
        }
        told.evidence = facts
        return told
    }

    static func needsDecision(_ state: String, in row: [String: JSONValue]) -> Bool {
        row["needs_input"] == .bool(true) || row["needs_authentication"] == .bool(true)
            || ["input-required", "auth-required", "waiting_on_you", "waiting_on_person", "waiting_approval", "waiting_for_approval"].contains(state)
    }

    private static func ended(_ state: String, in row: [String: JSONValue], answered: Bool) -> SessionStory.Ending {
        if needsDecision(state, in: row) { return .waiting }
        if ["failed", "error", "refused", "rejected", "interrupted"].contains(state) { return .failed }
        if ["cancelled", "canceled", "stopped"].contains(state) { return .stopped }
        if ["running", "working", "submitted", "queued", "pending", "accepted", "enqueued", "waiting", "sent", "delivered"].contains(state) { return .going }
        return answered || ["completed", "succeeded", "done", "answered", "replied"].contains(state) ? .answered : .unrecorded
    }

    private static func call(_ tool: String, _ input: [String: JSONValue]) -> JSONValue {
        .object(["tool": .string(tool), "input": .object(input)])
    }
}
