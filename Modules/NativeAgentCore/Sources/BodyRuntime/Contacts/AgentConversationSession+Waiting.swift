import MacNerves
import MindCore
import Foundation
import SenseCore
import NativeAgentCore
import PersistenceCore
// Blueprint: | `AgentConversationSession+Waiting.swift` | Checked waits and restart reads settle sends from retained handles or their restart cause. |
extension AgentConversationSession {
    private static let approvalWaitFailureCode = "agent_conversation_approval_unavailable"
    package static func waitForReply(turn: Turn, mac: MacOperationContext, conversation: AgentConversationContext, input: [String: JSONValue], scope: String,
        dataRoot: URL, admit: Bool = false,
                             read: @escaping Dispatch) async throws -> JSONValue {
        let store = AgentConversationStore(dataRoot: dataRoot)
        let records = try store.records()
        let send = input["exchange"]?.nonblankString
        let held = store.held
        let sent = send.flatMap { held.read($0).sent }
        let contact = try input["agent"]?.nonblankString ?? sent?.contact
            ?? send.flatMap { try Self.contact(forExchange: $0, in: records) }
        let selection = input["conversation_id"]?.nonblankString.map {
            store.selectConversationID($0, scope: scope, agent: contact, in: records)
        }
        guard let agent = contact ?? selection?.agent else {
            throw ToolFailureError("Which contact should I wait for?", argumentPath: "agent", effects: .none)
        }
        let pinned = named(input["conversation"]?.nonblankString, agent: agent, scope: scope, rows: records)
        let label = pinned.label
        let exact = input.filter { ["conversation_id", "message_id", "task_id"].contains($0.key) && $0.value != .null && $0.value != .string("") }
        let retained: AgentConversationRecord?
        if exact.isEmpty || send != nil {
            retained = nil
        } else if exact.count == 1, label == nil, let selection {
            retained = try selection.record.get()
        } else {
            retained = records.filter { row in
                row.agent == agent && exact.allSatisfy { key, value in
                    key == "conversation_id" ? row.conversationID.map(JSONValue.string) == value : row.readInput?[key] == value
                }
            }.max { $0.updatedAt < $1.updatedAt }
        }
        var selectors = exact
        selectors["agent"] = .string(agent)
        for key in ["conversation", "session_id", "__session_id", "details"] { selectors[key] = input[key] }
        let filters = admit ? input.filter { key, value in
            !key.hasPrefix("__") && !["seconds", "exchange"].contains(key) && selectors[key] == nil && value != .null && value != .string("")
        } : [:]
        let readInput = selectors.merging(filters) { selector, _ in selector }
        let asked: Double
        switch input["seconds"] {
        case nil, .null?: asked = 60
        case .int(let n)? where n > 0 && n <= 300: asked = Double(n)
        case .double(let n)? where n.isFinite && n > 0 && n <= 300: asked = n
        default: throw ToolFailureError("seconds must be positive and at most 300 (default 60).", argumentPath: "seconds", effects: .none)
        }
        let started = Date()
        let wait = ReplyWait(turn: turn, mac: mac, conversation: conversation, dataRoot: dataRoot, read: read,
                             agent: agent, started: started, deadline: started.addingTimeInterval(asked))
        if let send {
            return try await wait.exchange(send, sent: sent, records: records, exact: exact, input: readInput, store: store)
        }
        if !exact.isEmpty, retained == nil {
            var result = try await read("agent_read", readInput, turn, conversation, mac)
            if case .object(var fields) = result { fields["wait_outcome"] = .string("not_tracked"); result = .object(fields) }
            return result
        }
        let peer = try AgentPeerStore(dataRoot: dataRoot).list().first { "peer:" + $0.id == agent }
        if let peer, peer.ability == nil, ChatGPTDotIPCTransport.owns(peer) {
            return try await wait.dot(peer, input: readInput, filtered: !filters.isEmpty)
        }
        return try await wait.conversationReply(readInput, store: store, pinned: pinned.record, label: label,
                                                retained: retained, scope: scope, peer: peer, admission: admit ? selectors : nil, filtered: !filters.isEmpty)
    }

    private struct ReplyWait: Sendable {
        let turn: Turn
        let mac: MacOperationContext
        let conversation: AgentConversationContext
        let dataRoot: URL
        let read: Dispatch
        let agent: String
        let started: Date
        let deadline: Date

        private func change(after seen: Int, for row: AgentConversationRecord?) async {
            let wait = UUID()
            if let session = turn.session, let row, agent.hasPrefix("peer:") {
                let source = ContactThread.session(owner: String(agent.dropFirst("peer:".count)), conversation: row.conversationID)
                ChatTurnSteering.Speech.waiting(session, on: [source], id: wait, root: dataRoot)
            }
            defer { ChatTurnSteering.Speech.finishedWaiting(wait, root: dataRoot) }
            await AgentConversationRunning.shared.change(after: seen, until: deadline)
        }

        private func timed(_ snapshot: JSONValue, _ outcome: String) -> JSONValue {
            guard case .object(var fields) = snapshot else { return snapshot }
            fields["wait_outcome"] = .string(outcome)
            fields["waited_ms"] = .int(Int64(Date().timeIntervalSince(started) * 1000))
            return .object(fields)
        }

        func exchange(_ send: String, sent: HeldSend.Line?, records: [AgentConversationRecord], exact: [String: JSONValue],
                      input: [String: JSONValue], store: AgentConversationStore) async throws -> JSONValue {
            let tracked = sent.flatMap { $0.contact == agent ? $0 : nil }
            let chosen = input["conversation"]?.nonblankString
            let rows = AgentConversationStore.matching(chosen, in: records.filter { $0.agent == agent })
            let row: AgentConversationRecord? = if let tracked { rows.first { $0.id == tracked.row } } else {
                rows.first { $0.containsExchange(send) }
            }
            guard chosen == nil || row != nil, exact.allSatisfy({ row?.holds(send, $0.key, $0.value) == true }) else {
                throw AgentCommunicationError.invalid(.conversationMismatch,
                    "\(send) is not in the conversation the other selectors name. Nothing was read or waited on")
            }
            let reached = try AgentPeerStore(dataRoot: dataRoot).list().first { "peer:" + $0.id == agent }?.transport
            func awaited() throws -> Bool {
                guard tracked == nil else { return store.held.read(send).awaited }
                guard let now = try store.records().first(where: { $0.id == row?.id }) else { return false }
                guard now.operationID == send else { return now.queued?.contains { $0.id == send && $0.notSentReason == nil } == true }
                return try AgentConversationSession.replyInFlight(now, reached, dataRoot: dataRoot)
            }
            var outcome = "not_tracked"
            if tracked != nil || row != nil {
                turn[HeldSends.Carries.self]?.take(send, turn: turn, dataRoot: dataRoot)
                outcome = "nothing_in_flight"
                while !Task.isCancelled {
                    let seen = AgentConversationRunning.shared.seen
                    guard try awaited() else {
                        if outcome == "still_waiting" { outcome = "settled" }
                        break
                    }
                    outcome = "still_waiting"
                    if Date() >= deadline { break }
                    await change(after: seen, for: row)
                }
                if Task.isCancelled { outcome = "cancelled" }
            }
            var one = input
            one["exchange"] = .string(send)
            one["conversation"] = row.map { JSONValue.string($0.id) }
            let snapshot = try await read("agent_read", one, turn, conversation.withoutConsuming, mac)
            return timed(snapshot, outcome)
        }

        func dot(_ peer: AgentPeerContact, input: [String: JSONValue], filtered: Bool) async throws -> JSONValue {
            var seen = AgentConversationRunning.shared.seen
            var snapshot = try await read("agent_read", input, turn, conversation, mac)
            if AgentConversationSession.readRefused(snapshot) { return snapshot }
            var outcome = "nothing_in_flight"
            let identity = try AgentContactIdentity(dataRoot: dataRoot)
            while try ContactThread.mergedLines(dataRoot: dataRoot, owner: peer.id, identity: identity).last?.mine == true {
                outcome = "still_waiting"
                if Date() >= deadline { break }
                await AgentConversationRunning.shared.change(after: seen, until: deadline)
                try Task.checkCancellation()
                if Date() >= deadline { break }
                seen = AgentConversationRunning.shared.seen
                snapshot = try await read("agent_read", input, turn, conversation, mac)
                if AgentConversationSession.readRefused(snapshot) { return snapshot }
                outcome = "settled"
            }
            if filtered, outcome == "still_waiting" {
                snapshot = try await read("agent_read", input, turn, conversation, mac)
            }
            return timed(snapshot, outcome)
        }

        func conversationReply(_ readInput: [String: JSONValue], store: AgentConversationStore, pinned: AgentConversationRecord?,
                               label: String?, retained: AgentConversationRecord?, scope: String, peer: AgentPeerContact?,
                               admission: [String: JSONValue]?, filtered: Bool) async throws -> JSONValue {
            let selects = ["message_id", "task_id"].allSatisfy { readInput[$0] == nil } && agent.hasPrefix("peer:")
            if var newest = admission {
                if selects { newest["limit"] = .int(1) }
                let first = try await read("agent_read", newest, turn, conversation.withoutConsuming, mac)
                if AgentConversationSession.readRefused(first) { return first }
            }
            let transport = peer?.transport
            func pending(_ row: AgentConversationRecord) throws -> Bool {
                try AgentConversationSession.replyInFlight(row, transport, dataRoot: dataRoot)
                    || !AgentConversationSession.stoppedOrReleased(row) && AgentConversationSession.heldReplyPending(row, dataRoot: dataRoot)
            }
            var outcome = "nothing_in_flight"
            var latest: AgentConversationRecord?
            var watching: String?
            defer { HeldSends.publish(dataRoot: dataRoot) }
            defer { if let watching { AgentConversationRunning.shared.unwatch(watching) } }
            while !Task.isCancelled {
                let seen = AgentConversationRunning.shared.seen
                let rows = try store.records()
                guard let row = try (retained?.id ?? pinned?.id).flatMap({ id in rows.first { $0.id == id } })
                        ?? (retained == nil ? store.find(scopeSessionID: scope, agent: agent, label: label, in: rows) : nil),
                      retained == nil || row.operationID == retained?.operationID else { outcome = "not_opened"; break }
                latest = row
                if watching == nil { watching = row.id; AgentConversationRunning.shared.watch(row.id) }
                guard try pending(row) else {
                    if outcome != "nothing_in_flight" { outcome = "settled" }
                    break
                }
                outcome = "still_waiting"
                if Date() >= deadline { break }
                await change(after: seen, for: row)
            }
            if Task.isCancelled { outcome = "cancelled" }
            if let latest, watching != nil { turn[HeldSends.Carries.self]?.take(latest.operationID, turn: turn, dataRoot: dataRoot) }
            let gaveUp = ["still_waiting", "cancelled"].contains(outcome)
            if gaveUp, let row = latest, let id = watching {
                let released = try? store.update(id: row.id, operationID: row.operationID, touch: false) { _ in
                    AgentConversationRunning.shared.unwatch(id)
                    watching = nil
                }
                if let current = released {
                    latest = current
                    if outcome == "still_waiting", try !pending(current) { outcome = "settled" }
                }
            }
            let details = readInput["details"] == .bool(true)
            var snapshot: JSONValue = .null
            if !gaveUp || (filtered && !Task.isCancelled) {
                var last = readInput
                if selects, !filtered, !details { last["limit"] = .int(1) }
                snapshot = try await read("agent_read", last, turn, conversation.withoutConsuming, mac)
                if let row = latest { latest = try store.records().first { $0.id == row.id && $0.operationID == row.operationID } ?? row }
            }
            if !filtered, let latest, gaveUp || selects && !details && !AgentConversationSession.readRefused(snapshot) {
                snapshot = details ? AgentConversationView.detailed(latest, dataRoot: dataRoot) : AgentConversationSession.lastSend(latest, turn: turn, dataRoot: dataRoot)
            }
            guard case .object(var fields) = snapshot else { return .object(["wait_outcome": .string(outcome)]) }
            if transport == .grokBot, ["settled", "nothing_in_flight"].contains(outcome), !Task.isCancelled, let latest, agent.hasPrefix("peer:"),
               details || ContactStory.shows(latest.operationID, whole: snapshot),
               let delivered = AgentConversationView.reply(latest.sendEvidence), let message = latest.readInput?["message_id"]?.nonblankString {
                let clipped = latest.sendEvidence["reply_truncated"] == .bool(true)
                try GrokRequestStore(dataRoot: dataRoot).shown(message, peer: String(agent.dropFirst(5)), by: "wait") {
                    $0 == delivered || (clipped && $0.hasPrefix(delivered))
                }
            }
            let detail = switch outcome {
            case "settled": "The reply in flight settled while you waited; this is the conversation now."
            case "still_waiting": "Still in flight when the wait ran out; nothing was resent. Wait again, or carry on: the answer still arrives."
            case "not_opened": "There is no conversation with that contact here to wait on."
            case "cancelled": "The wait was stopped."
            default: "Nothing was in flight on this conversation, so there was nothing to wait for."
            }
            fields["wait_detail"] = .string(detail)
            return timed(.object(fields), outcome)
        }
    }

    static func lastSend(_ row: AgentConversationRecord, turn: Turn, dataRoot: URL) -> JSONValue {
        let peer = row.agent.hasPrefix("peer:") ? (try? AgentPeerStore(dataRoot: dataRoot).list())?.first { "peer:" + $0.id == row.agent } : nil
        return ContactStory(agent: row.agent, name: row.name, dataRoot: dataRoot, turn: turn, cursor: row.operationID, limit: 1)
            .told(AgentConversationView.storyHead(row, peer: peer, dataRoot: dataRoot))
    }
    static func inFlight(_ row: AgentConversationRecord, _ transport: AgentPeerTransport?, dataRoot: URL) throws -> Bool {
        try replyInFlight(row, transport, dataRoot: dataRoot) || AgentConversationRunning.shared.watched(row.id) || row.queueReservation != nil
            || row.queued?.contains(where: { $0.held == nil || $0.waitingForMac == true }) == true
    }
    static func inFlightAheadOfPerson(_ row: AgentConversationRecord, _ transport: AgentPeerTransport?, dataRoot: URL) throws -> Bool {
        try replyInFlight(row, transport, dataRoot: dataRoot) || AgentConversationRunning.shared.watched(row.id) || row.queueReservation != nil
            || row.queued?.contains(where: { $0.held == nil }) == true
    }
    static func replyInFlight(_ row: AgentConversationRecord, _ transport: AgentPeerTransport?, dataRoot: URL) throws -> Bool {
        if row.phase == "sending" { return !ownerless(row) }
        if try unsettledAttentionChecked(row, dataRoot: dataRoot) { return true }
        guard row.phase == "waiting" else { return false }
        if transport == .desktop || backgroundSend(row) { return !stoppedOrReleased(row) && AgentConversationRunning.shared.routeWatching(row: row.id,
            operation: row.operationID) }
            return !stoppedOrReleased(row)
    }
    static func backgroundSend(_ row: AgentConversationRecord) -> Bool {
        guard row.phase == "waiting", case .object(let receipt)? = row.receipt else { return false }
        return receipt["background_send"] == .bool(true)
    }
    static func settleInterrupted(dataRoot: URL, peers: [AgentPeerContact]?,
        read: (AgentConversationRecord, AgentPeerContact) async throws -> JSONValue) async throws {
        let store = AgentConversationStore(dataRoot: dataRoot)
        let running = AgentConversationRunning.shared
        let desktop = peers.map { Set($0.filter { $0.transport == .desktop }.map { "peer:" + $0.id }) }
        func orphaned(_ row: AgentConversationRecord) throws -> Bool {
            if unboundChat(row) { return false }
            if backgroundSend(row) { return !running.routeWatching(row: row.id, operation: row.operationID) }
            guard ownerless(row) else { return false }
            if row.phase == "waiting" { return desktop?.contains(row.agent) == true && !running.routeWatching(row: row.id, operation: row.operationID) }
            return try row.phase == "sending" || unsettledAttentionChecked(row, dataRoot: dataRoot) && !awaitingApproval(row)
        }
        let rows = try store.records()
        let newest = Dictionary(rows.compactMap { row in row.operationStartedAt.map { (row.agent, $0) } }, uniquingKeysWith: { max($0, $1) })
        func reached(_ row: AgentConversationRecord) {
            guard row.agent.hasPrefix("peer:"), let started = row.operationStartedAt, newest[row.agent] == started else { return }
            AgentPeerStore(dataRoot: dataRoot).clearUnavailable(peerID: String(row.agent.dropFirst(5)), since: started)
        }
        for row in rows where peers != nil || !row.agent.hasPrefix("peer:") {
            do {
                let peer = peers?.first { "peer:" + $0.id == row.agent && AgentConversationStore.sameRoute(row.peerRouteFingerprint, $0) }
                if let peer, [.a2a, .nativeAgent].contains(peer.transport), let input = row.readInput,
                   (peer.transport == .a2a ? input["task_id"]?.nonblankString != nil
                    : input["message_id"]?.nonblankString != nil && input["conversation_id"]?.nonblankString != nil),
                   try orphaned(row) || ownerless(row) && row.phase == "waiting" && row.automaticRead {
                    _ = try store.update(id: row.id, operationID: row.operationID, touch: false) {
                        guard try orphaned($0) || ownerless($0) && $0.phase == "waiting" && $0.automaticRead else { return }
                        if $0.phase == "sending" {
                            $0.receipt = .object(["status": .string("waiting"), "sent": .null, "completed": .bool(false),
                                "delivery": .string("unconfirmed")])
                        } else if case .object(var fields)? = $0.receipt {
                            fields["background_send"] = nil; $0.receipt = .object(fields)
                        }
                        $0.phase = "waiting"; $0.automaticRead = true; $0.nextReadAt = Date()
                    }
                    reached(row)
                    continue
                }
                if let peer, peer.transport == .desktopChat, row.phase == "waiting", row.conversationID == nil, row.readInput == nil,
                   ownerless(row), !stoppedOrReleased(row) {
                    _ = try store.update(id: row.id, operationID: row.operationID, touch: false) {
                        guard $0.phase == "waiting", $0.conversationID == nil, $0.readInput == nil else { return }
                        let unbound = $0.sendEvidence.merging(DesktopChatRoute.unbound(peerID: peer.id, app: $0.name)) { $1 }
                        absorb(.object(unbound), into: &$0)
                        if $0.personInitiated != true { $0.deliveryState = "delivering"; $0.automaticRead = true; $0.nextReadAt = Date() }
                    }
                    continue
                }
                guard try orphaned(row) else { continue }
                reached(row)
                let exchange = row.exchanges?.last(where: { $0.id == row.operationID })
                let cause = peer?.transport == .acp || peer?.transport == .mcpHost
                    ? "The app restarted while \(row.name) was answering and its run ended with it."
                    : "The app restarted and stopped watching for \(row.name)'s answer, which can no longer be read here."
                var receipt: JSONValue = .object(["status": .string("failed"), "reason": .string("runtime_restarted"), "sent": .null, "delivery": .string("failed"),
                    "completed": .bool(false), "terminal": .bool(true), "detail": .string(
                        cause + "\nYou sent:\n" + (exchange?.prompt ?? "The sent words were not retained.")
                        + "\nNothing was resent.")])
                if let peer, peer.transport == .acp, row.conversationID != nil {
                    var shown: [String: JSONValue] = [:]
                    var why = "its session does not show this message at the place it was sent"
                    do {
                        let replay = try await read(row, peer)
                        if case .object(let fields) = replay, !readRefused(replay) { shown = fields }
                        else { why = "its session could not be read" + (replay.objectValue?["detail"]?.nonblankString.map { ": " + $0 } ?? "") }
                    } catch is CancellationError { throw CancellationError() }
                    catch { why = "its session could not be read: " + error.localizedDescription }
                    try Task.checkCancellation()
                    let text = AgentConversationExchange.answer(shown).text
                    let replayed = shown["prompt"]?.nonblankString
                    let place: Int? = if case .int(let value)? = shown["prompt_place"] { Int(exactly: value) } else { nil }
                    let prompt = exchange?.prompt ?? "The sent words were not retained."
                    if let exchange, let replayed, exchange.wrote(replayed, at: place, earlier: row.exchanges ?? []) {
                        if text != nil {
                            receipt = try await store.retainReply(.object(shown), for: row)
                            _ = try record(receipt, for: row, store: store, peer: peer, background: backgroundSend(row))
                        } else {
                            receipt = .object(["status": .string("failed"), "reason": .string("runtime_restarted"), "sent": .null, "delivery": .string("delivered"),
                                "completed": .bool(false), "terminal": .bool(true), "detail": .string("""
                                    \(row.name) received your message: its session shows it. The app restarted before it answered, and \
                                    its run ended with it.\nYou sent:\n\(prompt)\nNothing was resent. The message is in \(row.name)'s \
                                    session: ask it to continue in this conversation instead of sending the message again.
                                    """)])
                        }
                    } else {
                        var unknown: [String: JSONValue] = ["status": .string("outcome_unknown"), "reason": .string("runtime_restarted"),
                            "sent": .null, "delivery": .string("unconfirmed"), "completed": .bool(false), "terminal": .bool(false),
                            "conversation_id": row.conversationID.map(JSONValue.string) ?? .null]
                        var detail = "The app restarted while \(row.name) was answering, and \(why), so whether it answered is unknown."
                        if let text {
                            unknown["unverified_reply"] = .string(AgentConversationExchange.clipped(text, limit: 8 * 1024).text)
                            unknown["untrusted_remote_data"] = .bool(true)
                            detail += " The last answer its session shows is kept beside it as unverified_reply and settles nothing."
                        }
                        unknown["detail"] = .string(detail + "\nYou sent:\n" + prompt + "\nNothing was resent.")
                        receipt = .object(unknown)
                    }
                }
                _ = try store.update(id: row.id, operationID: row.operationID, touch: false) {
                    if try orphaned($0) { absorb(receipt, into: &$0) }
                    guard $0.phase != "sending", $0.phase != "waiting" else { return }
                    if $0.agent.hasPrefix("peer:"), $0.personInitiated != true {
                        $0.deliveryState = "delivering"; $0.automaticRead = true; $0.nextReadAt = Date()
                    }
                }
            } catch let failure as ToolFailureError where failure.code == approvalWaitFailureCode {
                nativeLog("Conversation %@ remains held: %@", row.id, failure.localizedDescription)
            }
        }
    }
    static func ownerless(_ row: AgentConversationRecord) -> Bool {
        row.operationStartedAt.map { $0 < AbandonedTurnReconciler.processEpoch } == true
            && !AgentConversationRunning.shared.live(row: row.id, operation: row.operationID)
    }
    static func abandoned(_ row: AgentConversationRecord) -> Bool {
        let running = AgentConversationRunning.shared
        return (row.phase == "sending" || backgroundSend(row)) && !stoppedOrReleased(row)
            && !running.live(row: row.id, operation: row.operationID) && !running.routeWatching(row: row.id, operation: row.operationID)
    }
    static func unboundChat(_ row: AgentConversationRecord) -> Bool {
        !["sending", "waiting"].contains(row.phase) && row.conversationID == nil && !stoppedOrReleased(row)
            && row.sendEvidence["chat_unbound"] == .bool(true)
    }
    package static func unsettledAttention(_ row: AgentConversationRecord) -> Bool {
        if unboundChat(row) { return true }
        guard row.phase == "attention", !stoppedOrReleased(row), case .object(let value)? = row.receipt,
              value["sent"] != .bool(false) else { return false }
        let status = value["run_status"]?.nonblankString ?? value["status"]?.nonblankString ?? ""
        return ["outcome_unknown", "delivery_unknown"].contains(status) && value["terminal"] != .bool(true)
                && AgentConversationRunning.shared.live(row: row.id, operation: row.operationID)
            || AgentConversationRecord.approvalWaits(status)
    }
    static func unsettledAttentionChecked(_ row: AgentConversationRecord, dataRoot: URL) throws -> Bool {
        guard unsettledAttention(row) else { return false }
        let value = row.sendEvidence
        let status = value["run_status"]?.nonblankString ?? value["status"]?.nonblankString ?? ""
        if AgentConversationRecord.approvalWaits(status) {
            guard let approval = value["approvalId"]?.nonblankString else { return false }
            let inbox = ApprovalInbox(root: dataRoot)
            do { return try !inbox.decisionSettledUnlocked(approval) }
            catch {
                throw ToolFailureError("Conversation \(row.id), operation \(row.operationID), approval \(approval): "
                    + error.localizedDescription + " The send remains held; its outcome is unproven.",
                    effects: .unknown, owner: inbox.approvalsPath.path, code: approvalWaitFailureCode,
                    instruction: "Repair this send's exact approval evidence, then read the conversation again; do not resend it.",
                    recovery: .reconcile)
            }
        }
        return true
    }
    static func awaitingApproval(_ row: AgentConversationRecord) -> Bool {
        guard unsettledAttention(row) else { return false }
        let value = row.sendEvidence
        return AgentConversationRecord.approvalWaits(value["run_status"]?.nonblankString ?? value["status"]?.nonblankString ?? "")
    }
    package static func stoppedOrReleased(_ row: AgentConversationRecord) -> Bool {
        guard let stop = row.stop, stop.operationID == row.operationID else { return false }
        return ["stopped", "released"].contains(stop.state)
    }
}
