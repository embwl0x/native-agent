import MacNerves
import MindCore
import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AgentConversationSession+Presentation.swift` | Canonical receipt interpretation and retained-history reads through AgentConversationView |
extension AgentConversationSession {
    static func retainedProtocolRead(peer: AgentPeerContact?, agent: String, args: [String: JSONValue],
                                     store: AgentConversationStore, dataRoot: URL) -> JSONValue? {
        let keys: Set<String> = ["agent", "details", "session_id", "__session_id"]
        let locatorID: String
        let identity: [String: JSONValue]
        if peer?.transport == .a2a, let task = args["task_id"]?.nonblankString,
           Set(args.keys).isSubset(of: keys.union(["task_id"])) {
            identity = ["task_id": .string(task)]
            locatorID = task
        } else if peer?.transport == .nativeAgent, let message = args["message_id"]?.nonblankString,
                  let session = args["conversation_id"]?.nonblankString,
                  Set(args.keys).isSubset(of: keys.union(["message_id", "conversation_id"])) {
            identity = ["message_id": .string(message), "conversation_id": .string(session)]
            locatorID = message
        } else { return nil }

        let rows: [AgentConversationRecord]
        do { rows = try store.records(reconcilingApprovals: false) }
        catch { return AgentConversationView.readMessage(nil, id: locatorID, dataRoot: dataRoot, detail: error.localizedDescription) }
        var matches: [(row: AgentConversationRecord, exchange: AgentConversationExchange)] = []
        for row in rows where row.agent == agent {
            for exchange in row.exchanges ?? [] {
                let saved = ["task_id": exchange.taskID, "message_id": exchange.messageID,
                             "conversation_id": exchange.protocolConversationID].compactMapValues { $0.map(JSONValue.string) }
                if identity.allSatisfy({ saved[$0.key] == $0.value })
                    || exchange.id == row.operationID && identity.allSatisfy({ row.readInput?[$0.key] == $0.value }) {
                    matches.append((row, exchange))
                }
            }
        }
        if matches.count > 1, identity["task_id"] == nil {
            return AgentConversationView.readMessage(nil, id: locatorID, dataRoot: dataRoot,
                detail: "This protocol locator matches multiple retained sends. Use the exchange from the send you want.")
        }
        guard let match = matches.reversed().max(by: { $0.exchange.sentAt < $1.exchange.sentAt }),
              match.exchange.settledAt != nil, match.exchange.reply?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else { return nil }
        return AgentConversationView.readMessage(match.row, id: match.exchange.id, dataRoot: dataRoot)
    }

    static func staleSendReceipt(_ stale: AgentConversationStore.StaleSend, turn: Turn, conversation: AgentConversationContext,
                                 dataRoot: URL) -> JSONValue {
        let exchange = stale.exchange
        let seconds = Int(max(0, Date().timeIntervalSince(exchange.sentAt)))
        let age = seconds == 1 ? "1 second" : "\(seconds) seconds"
        let showHistory = conversation.returnsHistory && !SwiftNativeTurnEngine.peerContinuityTurn(turn)
        let detail = "Nothing was sent by this call. You already started sending a message in this conversation \(age) ago from another chat. "
            + (showHistory ? "Check the conversation before deciding. " : "") + "Send again only if you still mean to."
        let unseen = [exchange] + stale.later
        let times = unseen.map { NativeTimestampFormat.flooredOptionalMicrosecondUTCOffset($0.sentAt) }
        var fields: [String: JSONValue] = ["status": .string("refused"), "reason": .string("conversation_advanced"),
            "execution": .string("not_run"), "effects": .string("none"), "sent": .bool(false), "terminal": .bool(true),
            "automatic_resend": .bool(false), "detail": .string(detail), "prior_sent_at": .string(times[0])]
        if !stale.later.isEmpty {
            fields["later_sent_at"] = .array(times.dropFirst().map(JSONValue.string))
        }
        let receipt = JSONValue.object(fields)
        if showHistory {
            return AgentConversationHistoryView.adding(to: receipt, agent: stale.agent, name: stale.name,
                dataRoot: dataRoot, startingWith: unseen)
        }
        turn.rememberAgentExchangeTiming(times, ids: unseen.map(\.id))
        return receipt
    }

    static func routineRead(turn: Turn, mac: MacOperationContext, conversation: AgentConversationContext, workspace: WorkspaceOperation, agent: String,
        name: String, peer: AgentPeerContact?, row: AgentConversationRecord?,
                                    store: AgentConversationStore, args: [String: JSONValue], scope: String, dataRoot: URL,
                                    perform: Dispatch) async throws -> JSONValue {
        var result: JSONValue = .object(["agent": .string(name), "agent_id": .string(agent), "status": .string("no_history"), "state": .string("no_history")])
        if let row {
            let current: AgentConversationRecord
            if row.readInput == nil { current = row }
            else { current = try await refresh(turn: turn, mac: mac, conversation: conversation, row, store: store, input: args, perform: perform) }
            result = AgentConversationView.view(current, details: false, read: true, dataRoot: dataRoot,
                includeHistory: conversation.returnsHistory)
            consumeRead(result, turn: turn, peer: peer, message: current.readInput?["message_id"]?.nonblankString, scope: scope, conversation: conversation,
                            dataRoot: dataRoot)
        }
        let said = try ContactThread.mergedLines(dataRoot: dataRoot, owner: agent.hasPrefix("peer:") ? String(agent.dropFirst(5)) : agent,
            identity: AgentContactIdentity(dataRoot: dataRoot))
        let turns = try await AgentScreen.routineReplies(workspace: workspace, dataRoot: dataRoot).filter { turn in
            !said.contains { !$0.mine && $0.text == turn.text && abs($0.at.timeIntervalSince(turn.date ?? $0.at)) < 600 }
        }
        let talk = ContactThread.project((said + turns).sorted { $0.at < $1.at }.suffix(8), names: [agent: name], unattested: name)
        guard case .object(var fields) = result, !talk.isEmpty else { return result }
        if talk.contains(where: { !$0.mine }) {
            // A superseded ask’s late answer must not settle the current ask.
            if !["waiting", "sending"].contains(fields["state"]
                .flatMap { if case .string(let v) = $0 { v } else { nil } } ?? "") {
                fields["state"] = .string("replied")
            }
            fields["untrusted_remote_data"] = .bool(true)
        }
        fields["conversation"] = .array(talk.map { shown in
            .object(["at": shown.date.map { .string(ISO8601DateFormatter().string(from: $0)) } ?? .null, "from": .string(shown.speaker),
                     "text": .string(AgentScreen.clip(shown.text, 800))])
        })
        fields["conversation_note"] = .string("Oldest first: the messages sent and its replies, each reply after the message it answers.")
        return .object(fields)
    }
    static func refresh(turn: Turn, mac: MacOperationContext, conversation: AgentConversationContext, _ row: AgentConversationRecord,
        store: AgentConversationStore,
                                input: [String: JSONValue], perform: Dispatch) async throws -> AgentConversationRecord {
        // Without the locator its send retained, no remote read names this exchange: the conversation's own record is the read.
        guard var read = row.readInput else {
            return try store.update(id: row.id, operationID: row.operationID, touch: false) { $0.selected = true }
        }
        read["details"] = .bool(true)
        for key in ["session_id", "__session_id"] { read[key] = input[key] }
        let receipt = try await perform("agent_read", read, turn, conversation, mac)
        // Synchronous routes lack recovery endpoints; label retained results and never expose cached replies for undispatched reads.
        if readRefused(receipt) {
            throw readFailure(receipt, agent: row.agent)
        }
        if case .object(let value) = receipt, value["status"] == .string("nothing_to_read") || value["read"] == .bool(false) {
            return try store.update(id: row.id, operationID: row.operationID, touch: false) { $0.selected = true }
        }
        // A look is not news: the time moves only when the reply or state does.
        do {
            let receipt = try await store.retainReply(receipt, for: row)
            let refreshed = try store.update(id: row.id, operationID: row.operationID, touch: false) {
                var observed = $0
                absorb(receipt, into: &observed)
                let settledFailure = $0.phase != "sending" && $0.sendFailed
                let lateAnswer = observed.exchanges?.last(where: { $0.id == row.operationID })?.reply != nil
                if !settledFailure || lateAnswer || observed.sendFailed { $0 = observed }
                $0.selected = true
            }
            return refreshed
        } catch {
            if let now = try? store.records().first(where: { $0.id == row.id }), now.operationID != row.operationID { return now }
            throw error
        }
    }
    /// A read that returns a routine's saved answer to the asking chat consumes it, so its hand-over turn does not tell the same answer again.
    /// The read has already answered: a consumption that cannot be recorded owes its repair and never fails the read it rides on.
    static func consumeRead(_ result: JSONValue, turn: Turn, peer: AgentPeerContact?, message: String?, scope: String, conversation: AgentConversationContext,
                            dataRoot: URL) {
        guard conversation.consumesAnswer, let peer, peer.transport == .grokBot, let message, case .object(let fields) = result,
              let reply = fields["reply"]?.nonblankString else { return }
        do {
            try GrokRequestStore(dataRoot: dataRoot).shown(byReadIn: scope, message, peer: peer.id, reply: reply,
                                                           truncated: fields["reply_truncated"] == .bool(true))
        } catch {
            RepairOwed.owe(dataRoot, id: UUID().uuidString.lowercased(), kind: .message, steeredBy: turn.steeringStamp(), operation: "agent.read.consume:" + message,
                owner: GrokRequestStore(dataRoot: dataRoot).root.path,
                words: "A read returned \(peer.name)'s saved answer but could not record it as taken: " + error.localizedDescription
                    + "; its hand-over may tell the same answer again.",
                lever: "Repair the saved request's hand-over state against the answer the read returned.")
        }
    }
    static func record(_ receipt: JSONValue, for row: AgentConversationRecord,
                               store: AgentConversationStore, peer: AgentPeerContact?,
                               firstActivity: Date? = nil, inline: Bool = false, background: Bool = false,
                               queued: Bool = false, stopped: Bool = false) throws -> AgentConversationRecord {
        try store.update(id: row.id, operationID: row.operationID) {
            // Preserve an already-settled answer; a background send settles only its own running exchange.
            guard $0.phase == "sending" || background && backgroundSend($0) else { return }
            absorb(receipt, into: &$0)
            // A held send's record begins before the row that hands it out is saved: no held message goes out without its record.
            if heldSend($0) {
                let task = if case .object(let fields) = receipt { fields["task_id"]?.nonblankString } else { nil as String? }
                try store.held.send($0, conversation: $0.conversationID ?? AgentConversationStore.heldThread(peerID: String($0.agent.dropFirst(5))),
                    task: task)
            }
            if stopped {
                let detail = if case .object(let fields) = receipt { fields["detail"]?.nonblankString } else { nil as String? }
                $0.stop = AgentConversationStop(state: "released", operationID: row.operationID, at: Date(), detail: detail
                    ?? stoppedDetail(row.name))
                $0.phase = "ready"
            }
            $0.automaticRead = $0.phase == "waiting" && $0.readInput != nil
                && (peer?.transport == .a2a || peer?.transport == .nativeAgent)
            $0.nextReadAt = $0.automaticRead ? Date() : nil
            let macHeld = $0.sendEvidence["reason"] == .string("mac_busy") && $0.sendStatus == "held"
            if !isRefusal(receipt) || macHeld { $0.selected = true }
            if let firstActivity, let index = $0.exchanges?.lastIndex(where: { $0.id == row.operationID }) {
                $0.exchanges?[index].firstActivityAt = firstActivity
            }
            $0.shownInline = inline && $0.phase != "waiting" && !heldReplyPending($0, dataRoot: store.held.dataRoot) ? $0.operationID + ":" + $0.phase : nil
            // Publish settlement and delivery together, before a queued sender can observe the finished exchange and advance this conversation.
            if background, $0.personInitiated != true, $0.phase != "waiting", !heldReplyPending($0, dataRoot: store.held.dataRoot), !$0.automaticRead,
               !macHeld, !stoppedOrReleased($0), !AgentConversationRunning.shared.watched($0.id) {
                $0.deliveryState = "delivering"; $0.automaticRead = true; $0.nextReadAt = Date()
            }
            if queued, !macHeld, $0.personInitiated != true, peer != nil, !$0.automaticRead, $0.phase != "waiting",
               case .object(let fields)? = $0.receipt, AgentConversationView.reply(fields) != nil || fields["sent"] == .bool(false) {
                $0.deliveryState = "delivering"; $0.automaticRead = true; $0.nextReadAt = Date()
            }
        }
    }
    static func threadID(_ row: AgentConversationRecord) -> String? {
        if row.agent.hasPrefix("peer:") { return ContactThread.session(owner: String(row.agent.dropFirst(5)), conversation: row.conversationID) }
        return nil
    }
    static func noting(_ result: JSONValue, carried: AgentConversationRecord?) -> JSONValue {
        guard let carried, let last = carried.exchanges?.last, case .object(var fields) = result else { return result }
        let when = last.settledAt ?? last.sentAt
        guard let seconds = Int(exactly: max(0, Date().timeIntervalSince(when)).rounded(.towardZero)) else {
            fields["thread_note"] = .string("The saved conversation date is invalid; preserve and repair its history before continuing.")
            return .object(fields)
        }
        let ago = seconds < 5400 ? "\(max(1, seconds / 60)) minutes" : seconds < 172_800 ? "\(seconds / 3600) hours" : "\(seconds / 86400) days"
        fields["thread_note"] = .string("""
            No conversation was named, so this went on in “\(carried.label)”, begun in another chat; its last message was \(ago) earlier \
            (\(ISO8601DateFormatter().string(from: when))). Name a conversation, or pass new_conversation: true, to keep a new topic apart.
            """)
        return .object(fields)
    }
    static func named(_ label: String?, agent: String, scope: String, rows: [AgentConversationRecord]) -> (label: String?, record: AgentConversationRecord?) {
        guard let label else { return (nil, nil) }
        let rows = rows.filter { $0.agent == agent }
        let exact = AgentConversationStore.conversation(label, scope: scope, in: rows)
        return exact.map { ($0.label, $0) } ?? (label, nil)
    }
    static func readFailure(_ receipt: JSONValue, agent: String) -> ToolFailureError {
        let reply = ToolResult(receipt)
        let fields: [String: JSONValue] = if case .object(let value) = receipt { value } else { [:] }
        let remedy: [String: JSONValue] = if case .object(let value)? = reply.remedy { value } else { [:] }
        let call = remedy["next_call"].flatMap { $0.objectValue }.flatMap { try? JSONValue.object($0).serialize(pretty: false) }
        let kind = remedy["kind"]?.nonblankString
        let status = fields["status"]?.nonblankString
        return ToolFailureError(fields["detail"]?.nonblankString ?? fields["error"]?.nonblankString ?? "The agent read returned no conversation receipt.",
            effects: .none, owner: remedy["owner"]?.nonblankString ?? agent,
            nextCall: call ?? (kind == "terminal" || remedy["tap"] != nil ? nil : ToolFailureError.call("app", ["action": .string("agent.contacts")])),
            tap: remedy["tap"]?.nonblankString, personDecides: kind == "person_decides",
            code: fields["failure_code"]?.nonblankString ?? fields["reason"]?.nonblankString ?? status ?? "agent_conversation_read_unavailable",
            status: status.flatMap(ToolFailureError.Status.init(rawValue:)) ?? (["blocked", "denied", "blocked_by_trust"].contains(status ?? "")
                || AgentConversationRecord.approvalWaits(status ?? "") ? .refused : .failed),
            instruction: remedy["instruction"]?.nonblankString ?? "Read contacts for this agent's access requirement before opening the conversation.",
            recovery: kind.flatMap(ToolFailureError.Recovery.init(rawValue:)) ?? (call == nil ? .inspect : .repair))
    }
    package static func absorb(_ receipt: JSONValue, into row: inout AgentConversationRecord) {
        var receipt = receipt
        if row.phase != "sending", case .object(let previous)? = row.receipt,
           let path = previous["filePath"], case .object(var fields) = receipt, fields["filePath"] == nil {
            fields["filePath"] = path
            receipt = .object(fields)
        }
        // A lookup before its work is visible, or while its receipt is unreadable, is not a terminal no-reply result.
        if row.readInput != nil, row.phase == "waiting",
           case .object(let root) = receipt,
           ["not_found", "unavailable", "unknown"].contains(root["status"]?.nonblankString ?? ""),
           root["terminal"] != .bool(true), root["sent"] != .bool(false) {
            return
        }
        row.receipt = AgentConversationStore.cacheReceipt(receipt)
        guard case .object(let root) = receipt else { row.phase = "attention"; return }
        let value = row.sendEvidence
        if let conversation = value["conversation_id"]?.nonblankString ?? value["conversationId"]?.nonblankString { row.conversationID = conversation }
        else if let thread = value["thread_id"]?.nonblankString { row.conversationID = "codex:" + thread }
        else if value["conversation_id"] == .null { row.conversationID = nil }
        if case .object(let action)? = root["read_with"], case .object(var read)? = action["input"] {
            read["details"] = .bool(true); row.readInput = read
        } else if let locator = AgentConversationRouting.readLocator(agent: row.agent,
            message: value["message_id"] ?? value["messageId"] ?? value["matched_message_id"],
            conversation: row.conversationID.map(JSONValue.string), task: value["task_id"]),
                  case .object(let action) = locator, case .object(var read)? = action["input"] {
            read["details"] = .bool(true); row.readInput = read
        }
        let state = row.sendStatus
        // Pull-host messages stay held until taken; they must not keep the thread busy.
        if state == "held" {
            row.phase = "ready"
        } else if isRefusal(receipt) || AgentConversationRecord.approvalWaits(state) || ["failed", "interrupted", "waiting_on_you",
            "waiting_on_person", "waiting on you", "outcome_unknown", "unavailable", "cancelled", "canceled", "stopped", "reconnect_required",
                "session_unavailable"].contains(state) {
            row.phase = "attention"
        } else if row.agent.hasPrefix("peer:"), ["answered", "replied"].contains(state), value["reply"] == nil, value["answer"] == nil {
            // "Answered" without a reply field is a status, never an answer.
            row.phase = "attention"
        } else if (value["needs_input"] == .bool(true) || value["completed"] == .bool(true)
                    || value["terminal"] == .bool(true) || ["replied", "completed", "succeeded", "done", "answered"].contains(state))
                        && AgentConversationDelivery.accepted(row) {
            row.phase = "ready"
        } else if ["enqueued", "queued", "running", "working", "submitted", "accepted", "delivering", "pending", "delivered", "sent",
            "delivery_unknown", "waiting"].contains(state) {
            row.phase = "waiting"
        } else if AgentConversationView.reply(value) != nil {
            row.phase = "ready"
        } else { row.phase = "attention" }
        if row.phase != "waiting" { row.nextReadAt = nil; row.automaticRead = false }
    }
    static func confirmedNotSent(_ row: AgentConversationRecord) -> Bool {
        guard case .object(let receipt)? = row.receipt,
              receipt["sent"] == .bool(false) else { return false }
        // Only a new explicit message may try again after a pre-dispatch refusal. Pending approvals and uncertain/accepted sends still require recovery; the
        // adapter rechecks current authority and connection on every attempt.
        return ["reconnect_required", "unavailable", "needs_setup", "no_outbound_route",
                "blocked", "denied", "blocked_by_trust", "busy", "invalid_arguments"].contains(receipt["status"]?.nonblankString ?? "")
    }
    static func isRefusal(_ receipt: JSONValue) -> Bool {
        guard case .object(let row) = receipt else { return true }
        return readRefused(receipt) || row["sent"] == .bool(false)
            || ["needs_setup", "no_outbound_route"].contains(row["status"]?.nonblankString ?? "")
    }
    /// Read refusals require errors or explicit gates; `sent: false` and missing outbound routes permit reads.
    package static func readRefused(_ receipt: JSONValue) -> Bool {
        guard case .object(let row) = receipt else { return true }
        if ["needs_setup", "no_outbound_route"].contains(row["status"]?.nonblankString ?? "") { return false }
        let reply = ToolResult(.object(row.filter { $0.key != "result" }))
        return (row["terminal"] != .bool(true) && reply.carriesFailureEvidence)
            || AgentConversationRecord.approvalWaits(row["status"]?.nonblankString ?? "")
    }
    static func unknownContact(_ agent: String, contacts: [(String, String)]) -> JSONValue {
        let requested = Array(agent.lowercased())
        struct Candidate { let id: String; let name: String; let distance: Int }
        var ranked: [Candidate] = contacts.map { Candidate(id: $0.0, name: $0.1, distance: characterEditDistance(requested, Array($0.1.lowercased()))) }
        ranked.sort { (a: Candidate, b: Candidate) -> Bool in
            a.distance == b.distance ? a.name < b.name : a.distance < b.distance
        }
        let nearest: [JSONValue] = ranked.prefix(3).map { (candidate: Candidate) -> JSONValue in
            .object(["agent": .string(candidate.id), "name": .string(candidate.name)])
        }
        return .object(["status": .string("unknown_contact"), "state": .string("unknown_contact"),
            "agent": .string(agent), "nearest_contacts": .array(nearest), "effects": .string("none"),
            "execution": .string("not_run"), "effect": .string("none"),
            "detail": .string("No contact has that name. Choose one of the nearest contacts or read agent.contacts.")])
    }
    static func agentIsBot(_ input: [String: JSONValue]) -> Bool {
        input["agent"]?.nonblankString?.hasPrefix("bot:") == true
    }
    static func attention(_ name: String, label: String, _ text: String) -> JSONValue {
        .object(["agent": .string(name), "conversation": .string(label), "state": .string("attention"), "detail": .string(text), "sent": .bool(false)])
    }
    static func notSent(_ name: String, label: String, _ reason: String, item: String? = nil) -> JSONValue {
        var fields: [String: JSONValue] = ["agent": .string(name), "conversation": .string(label),
            "status": .string("not_sent"), "state": .string("not_sent"), "sent": .bool(false), "terminal": .bool(true),
            "completed": .bool(false), "detail": .string(reason)]
        if let item { fields["queued_id"] = .string(item) }
        return .object(fields)
    }
}
