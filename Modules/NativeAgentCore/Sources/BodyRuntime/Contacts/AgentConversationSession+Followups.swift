import MindCore
import MacNerves
import Foundation
import SenseCore
import NativeAgentCore
import PersistenceCore
// Blueprint: | `AgentConversationSession+Followups.swift` | Queued sends keep the initiating live turn; restart checks each saved continuation. |

extension AgentConversationSession {
    static func queue(turn: Turn, mac: MacOperationContext, conversation: AgentConversationContext, workspace: WorkspaceOperation,
        behind row: AgentConversationRecord, name: String, peer: AgentPeerContact?,
                              args: [String: JSONValue], expectsReply: JSONValue?, scope: String, surface: String, dataRoot: URL,
                              continuingTurn: Turn?, resend: UserInitiatedSend.Resend?, perform: @escaping Dispatch) throws -> JSONValue? {
        guard let text = args["text"]?.nonblankString else { return nil }
        let store = AgentConversationStore(dataRoot: dataRoot)
        let transport = peer?.transport
        var arguments = args
        arguments["expects_reply"] = expectsReply
        guard let queued = try store.enqueue(id: row.id, scopeSessionID: scope, text: text,
                byPerson: turn.userInitiatedSend?.matches(args) == true, turn: turn,
                arguments: arguments, continuingTurn: continuingTurn, peer: peer, resend: resend,
                stillInFlight: { try inFlight($0, transport, dataRoot: dataRoot) }) else { return nil }
        let (saved, item) = queued
        let carried = args.filter { ["session_id", "__session_id"].contains($0.key) }
        _ = AgentConversationRunning.shared.adopt(item.id)
        AgentConversationRunning.shared.launch(item.id) {
            await sendWhenSettled(turn: turn, mac: mac, conversation: conversation, workspace: workspace, row: row.id, item: item.id,
                agent: row.agent, carried: carried,
                                  transport: transport, scope: scope, surface: surface, dataRoot: dataRoot, perform: perform)
        }
        guard let current = try store.records().first(where: { $0.id == saved.id }) else {
            throw AgentConversationStore.Failure(message: "The accepted queue's conversation is missing; inspect its saved record before another send.")
        }
        if let reason = current.queued?.first(where: { $0.id == item.id })?.notSentReason {
            var fields = JSONValue.objectOrEmpty(notSent(name, label: current.label, reason, item: item.id))
            AgentConversationView.addMessageFacts(to: &fields, row: current, id: item.id, dataRoot: dataRoot)
            return .object(fields)
        }
        let ahead = (saved.queued ?? []).filter { $0.held == nil && $0.id != item.id }.count
        let awaitingCard = awaitingApproval(saved)
        let blocker = awaitingCard ? "your earlier message to \(name), which waits on the user's card" : "the reply in progress from \(name)"
        let lever = awaitingCard ? "It goes by itself once that card is decided, approved or not; agent_cancel takes the card back, and with clear_queue: true this message too."
            : "It goes by itself, in order, when that reply settles; agent_cancel stops the reply in progress."
        var fields: [String: JSONValue] = ["agent": .string(name), "agent_id": .string(row.agent), "conversation": .string(saved.label),
            "state": .string("queued"), "queued": .bool(true), "sent": .bool(false), "queued_id": .string(item.id),
            "queue_position": .int(Int64(ahead + 1)),
            "detail": .string("Queued behind \(blocker)" + (ahead > 0 ? " and \(ahead) earlier queued message\(ahead == 1 ? "" : "s")" : "")
                + ". Do not send it again. " + lever)]
        AgentConversationView.addMessageFacts(to: &fields, row: current, id: item.id, dataRoot: dataRoot)
        return .object(fields)
    }
    static func queueUnattended(_ row: AgentConversationRecord) -> Bool {
        (row.queued ?? []).contains {
            !$0.wasQueuedInThisProcess && ($0.held == nil || $0.waitingForMac == true) && !AgentConversationRunning.shared.waiting($0.id)
        } || row.queueReservation.map { !AgentConversationRunning.shared.waiting($0) } == true
    }
    package static func orphanedQueues(dataRoot: URL, peers: [AgentPeerContact]?,
        read: (AgentConversationRecord, AgentPeerContact) async throws -> JSONValue) async throws
        -> (rows: [AgentConversationRecord], waitingForContacts: Bool) {
        try await settleInterrupted(dataRoot: dataRoot, peers: peers, read: read)
        let records = try AgentConversationStore(dataRoot: dataRoot).records()
        let rows = records.filter { row in
            guard peers != nil || !row.agent.hasPrefix("peer:") else { return false }
            return queueUnattended(row)
        }
        return (rows, peers == nil && records.contains { $0.agent.hasPrefix("peer:") })
    }
    @discardableResult
    package static func resumeQueued(turn: Turn, mac: MacOperationContext, conversation: AgentConversationContext, workspace: WorkspaceOperation,
        _ row: AgentConversationRecord, dataRoot: URL, liveOperation: String? = nil, perform: @escaping Dispatch) -> Bool {
        let store = AgentConversationStore(dataRoot: dataRoot)
        let afterRestart = liveOperation == nil
        do {
        let peers = try AgentPeerStore(dataRoot: dataRoot).listIfPresent()
        if afterRestart, peers == nil, row.agent.hasPrefix("peer:") { return false }
        let transport = peers?.first { "peer:" + $0.id == row.agent }?.transport
        if row.agent.hasPrefix("peer:"), transport == nil {
            throw AgentConversationStore.Failure(message: """
                Queued conversation \(row.id) names a contact not present in the checked address book. Resolve its identity before resuming; no \
                message was sent.
                """)
        }
        if let reserved = row.queueReservation, afterRestart || reserved == liveOperation, !AgentConversationRunning.shared.waiting(reserved) {
            _ = try store.releaseReservation(id: row.id, item: reserved)
        }
        for item in row.queued ?? [] where item.held == nil || item.waitingForMac == true {
            guard afterRestart ? !item.wasQueuedInThisProcess : item.id == liveOperation,
                  AgentConversationRunning.shared.adopt(item.id) else { continue }
            if afterRestart && item.byPerson == true {
                defer { AgentConversationRunning.shared.release(item.id) }
                try store.refuseQueued(id: row.id, item: item, reason:
                    "Not sent: the app restarted before this send began. It was yours to make; send it again if it is still wanted.")
                continue
            }
            let scope = item.scopeSessionID ?? row.scopeSessionID
            if afterRestart, let caller = peers?.first(where: { scope.hasPrefix(ContactThread.prefix(owner: $0.id)) }) {
                defer { AgentConversationRunning.shared.release(item.id) }
                try store.refuseQueued(id: row.id, item: item, reason: """
                    Not sent: the app restarted while this message waited, and \(caller.name)'s request that admitted it does not carry over a \
                    restart. Send it again if it is still wanted.
                    """)
                continue
            }
            let route = row.replyRoute.map { saved in
                ChatToolSessionContext.ReplyRoute(surface: saved["surface"] ?? row.sourceSurface, destinationId: saved["destinationId"],
                    threadId: saved["threadId"], sourceKey: saved["sourceKey"], replyTo: saved["replyTo"],
                    correlationId: saved["correlationId"], requesterUserId: saved["requesterUserId"])
            }
            let resumed = turn.with(\.envelope, turn.envelope.map { $0.withDeliveryRoute(route) })
            AgentConversationRunning.shared.launch(item.id) {
                    await sendWhenSettled(turn: resumed, mac: mac, conversation: conversation, workspace: workspace, row: row.id, item: item.id,
                        agent: row.agent, carried: [:],
                                          transport: transport, scope: item.scopeSessionID ?? row.scopeSessionID, surface: row.sourceSurface,
                                          dataRoot: dataRoot, afterRestart: afterRestart, perform: perform)
            }
        }
        } catch {
            nativeLog("Conversation %@'s queued messages stay queued: %@", row.id, error.localizedDescription)
            return false
        }
        return true
    }
    private static func sendWhenSettled(turn: Turn, mac: MacOperationContext, conversation: AgentConversationContext, workspace: WorkspaceOperation,
        row id: String, item: String, agent: String,
                                        carried: [String: JSONValue], transport: AgentPeerTransport?,
        scope: String, surface: String, dataRoot: URL, afterRestart: Bool = false, perform: @escaping Dispatch) async {
        defer { AgentConversationRunning.shared.release(item) }
        let store = AgentConversationStore(dataRoot: dataRoot)
        let presence = NotificationCenter.default.addObserver(for: MacPersonInput.PresenceChanged.self) { message in
            if !message.here { AgentConversationStore.release(dataRoot: dataRoot) }
        }
        let drivers = await MacAttentionSessionStore.shared.driverChanges()
        let driverChanges = Task {
            for await _ in drivers {
                AgentConversationStore.release(dataRoot: dataRoot)
            }
        }
        defer { NotificationCenter.default.removeObserver(presence); driverChanges.cancel() }
        MacPersonInput.start()
        AgentConversationStore.release(dataRoot: dataRoot)
        let approvals = await ApprovalLifecycleBus.shared.events()
        let approvalChanges = Task {
            for await event in approvals where event.phase == .resolved || event.phase == .executed {
                AgentConversationRunning.shared.changed()
            }
        }
        defer { approvalChanges.cancel() }
        let ready: (AgentConversationRecord) throws -> Bool = {
            try !replyInFlight($0, transport, dataRoot: dataRoot) && !AgentConversationRunning.shared.watched($0.id) && $0.deliveryState != "delivering"
        }
        while !Task.isCancelled {
            let seen = AgentConversationRunning.shared.seen
            do {
                guard let row = try store.records().first(where: { $0.id == id }) else { return }
                guard row.queued?.contains(where: { $0.id == item && ($0.held == nil || $0.waitingForMac == true) }) == true else { return }
                if let taken = try store.takeQueued(id: id, item: item, ready: ready) {
                    var input = (taken.arguments ?? [:]).merging(carried) { _, current in current }
                    input["agent"] = .string(agent)
                    input["text"] = .string(taken.text)
                    input["conversation"] = .string(id)
                    let why: String
                    do {
                        let dispatchTurn = afterRestart ? try taken.resumed(on: turn) : turn
                        let result = try await withAgentMacDriver(mac, driver: nil) { mac in
                            try await dispatch(turn: dispatchTurn, mac: mac, conversation: conversation, workspace: workspace,
                                tool: "agent_message", input: input, surface: surface, scope: scope, dataRoot: dataRoot,
                                reservation: taken.id, perform: perform)
                        }
                        if case .object(let fields) = result, let detail = fields["detail"]?.nonblankString { why = detail }
                        else { why = "The call returned without a reason; this reservation's send never began." }
                    } catch { why = error.localizedDescription }
                    try store.refuseQueued(id: id, item: taken, reason: "Not sent: " + why, reserved: true)
                    if try store.records().first(where: { $0.id == id })?.queued?.contains(where: { $0.id == item && ($0.waitingForMac == true
                        || $0.held == nil) }) == true {
                        continue
                    }
                    return
                }
            } catch { nativeLog("Conversation %@'s queued message stays queued: %@", id, error.localizedDescription) }
            await AgentConversationRunning.shared.change(after: seen)
        }
    }

    static func withdraw(_ send: String, agent: String, name: String, peer: AgentPeerContact?, label: String?, scope: String,
                         rows: [AgentConversationRecord], store: AgentConversationStore, turn: Turn) async throws -> JSONValue {
        let asking = rows.first { $0.agent == agent && $0.card(awaiting: send) != nil }
        let sent: (row: String?, byPerson: Bool?, scope: String?)
        if let asking { sent = (asking.id, asking.exchanges?.last(where: { $0.id == send })?.byPerson, asking.scopeSessionID) }
        else if let held = store.held.read(send).sent, held.contact == agent { sent = (held.row, held.byPerson, held.scope) }
        else {
            return try AgentStopped(stopped: false, detail: "No message of yours to \(name) is waiting as \(send). Nothing was withdrawn.",
                                    withdrawn: false, agent: name, exchange: send).answer(status: "not_found", ["effects": .string("none")])
        }
        guard let row = rows.first(where: { $0.id == sent.row && $0.agent == agent }),
              sent.byPerson != true || (sent.scope ?? row.scopeSessionID) == scope else {
            throw AgentConversationStore.Failure(
                message: "The held message's conversation is unavailable in its original chat. Nothing was withdrawn.")
        }
        if let label, !AgentConversationStore.matching(label, in: rows.filter { $0.agent == agent }).contains(where: { $0.id == row.id }) {
            throw AgentConversationStore.Failure(
                message: "\(send) was sent in the conversation \"\(row.label)\", not \"\(label)\". Nothing was withdrawn.")
        }
        if let card = asking?.card(awaiting: send) {
            return try await takeBack(card, send: send, name: name, row: row, store: store, cleared: 0, turn: turn)
        }
        guard AgentConversationStore.sameRoute(row.peerRouteFingerprint, peer) else {
            return attention(name, label: row.label,
                AgentConversationStore.routeChanged)
        }
        return try await withdraw(send, name: name, row: row.id, store: store)
    }

    private static func takeBack(_ card: String, send: String, name: String, row: AgentConversationRecord, store: AgentConversationStore,
                                 cleared: Int, turn: Turn) async throws -> JSONValue {
        let left = cleared > 0 ? " The queued messages were withdrawn." : ""
        func taken(_ detail: String, withdrawn: Bool) -> AgentStopped {
            AgentStopped(stopped: false, detail: detail + left, stopState: withdrawn ? "stopped" : nil, withdrawn: withdrawn,
                         queueCleared: cleared > 0 ? cleared : nil, agent: name, agentID: row.agent, conversation: row.label,
                         exchange: send, approvalID: card, sent: withdrawn ? false : nil)
        }
        do {
            try await ApprovalInbox(root: store.held.dataRoot).withdraw(card,
                by: turn.envelope?.workIdentity == contactStop ? ApprovalInbox.sendStopped : ApprovalInbox.agentWithdrew)
        } catch {
            var receipt: [String: JSONValue] = ["effects": .string(cleared > 0 ? "occurred" : "none")]
            if let code = (error as? ToolFailureError)?.code { receipt["reason"] = .string(code) }
            return try taken(error.localizedDescription, withdrawn: false).answer(status: "refused", receipt)
        }
        return try taken("Your message to \(name) was not sent: its card is taken back and the user is no longer asked.", withdrawn: true)
            .answer(status: "ok", ["effects": .string("occurred")])
    }

    private static func withdraw(_ send: String, name: String, row: String?, store: AgentConversationStore) async throws -> JSONValue {
        let withdrew = try await store.held.withdraw(send)
        if withdrew, let row { try store.clearQueued(id: row, onlyHeld: send) }
        let now = store.held.read(send)
        let detail = withdrew
            ? "Your message to \(name) is withdrawn: nothing waits on its answer now. If \(name) answers it, that comes as a message of its own."
            : now.answered != nil ? "\(name) already answered it; nothing was withdrawn."
            : now.withdrawn != nil ? "It was already withdrawn; nothing waits on its answer."
            : "Your message to \(name) still waits on its answer: \(now.unreadable ?? "it could not be withdrawn"). Repair its record, then withdraw it again."
        return try AgentStopped(stopped: false, detail: detail, withdrawn: withdrew, agent: name, exchange: send)
            .answer(status: withdrew ? "ok" : now.owed ? "failed" : "no_change", ["effects": .string(withdrew ? "occurred" : "none")])
    }

    static let contactStop = "mac_ui:contact.stop"

    static func cancel(turn: Turn, mac: MacOperationContext, conversation: AgentConversationContext, _ previous: AgentConversationRecord?, name: String,
        peer: AgentPeerContact?, clearQueue: Bool,
                               args: [String: JSONValue], store: AgentConversationStore, dataRoot: URL,
                               perform: Dispatch) async throws -> JSONValue {
        guard let row = previous else {
            return try AgentStopped(stopped: false, detail: "There is no conversation with \(name) here to stop.", agent: name, state: "not_opened")
                .answer(status: nil)
        }
        guard let latest = try store.records().first(where: { $0.id == row.id }) else {
            throw AgentConversationStore.Failure(
                message: "The current conversation is unavailable; nothing was stopped. Read the contact again before requesting Stop.")
        }
        guard latest.scopeSessionID == row.scopeSessionID, latest.operationID == row.operationID else {
            throw AgentConversationStore.Failure(
                message: "The displayed send has moved on; its newer send was not stopped. Read the contact again before requesting Stop.")
        }
        if let card = latest.card(awaiting: latest.operationID) {
            let cleared = clearQueue ? try store.clearQueued(id: latest.id) : 0
            return try await takeBack(card, send: latest.operationID, name: name, row: latest, store: store, cleared: cleared, turn: turn)
        }
        if heldReplyPending(latest, dataRoot: dataRoot) {
            return try await withdraw(latest.operationID, name: name, row: latest.id, store: store)
        }
        let orphan = abandoned(latest)
        let flying = try orphan || replyInFlight(latest, peer?.transport, dataRoot: dataRoot)
        var owner: [String: JSONValue] = ["agent": .string(latest.agent)]
        for key in ["session_id", "__session_id"] { owner[key] = args[key] }
        if flying {
            if case .object(let receipt)? = latest.receipt, receipt["terminal"] != .bool(true), let task = receipt["task_id"]?.nonblankString {
                owner["task_id"] = .string(task)
            }
            if let message = latest.readInput?["message_id"]?.nonblankString { owner["message_id"] = .string(message) }
            if let conversation = latest.conversationID { owner["conversation_id"] = .string(conversation) }
        }
        let result = try await perform("agent_cancel", owner, turn, conversation, mac)
        guard case .object(let fields) = result else { return result }
        let state = fields["status"]?.nonblankString ?? "cannot_stop"
        guard ["stopped", "stopping", "cannot_stop", "not_here"].contains(state) else { return result }
        let heldNow = latest.queued?.contains(where: { $0.id == latest.operationID && $0.waitingForMac == true }) == true
        let heldOperation = latest.operationID
        let withdrawal = Result { clearQueue || heldNow ? try store.clearQueued(id: row.id, onlyHeld: clearQueue ? nil : heldOperation) : 0 }
        do {
            return try await settle {
                let running = AgentConversationRunning.shared
                let stoppedSend = await running.stop(row: latest.id, operation: latest.operationID)
                let cleared = try withdrawal.get()
                guard let current = try store.records().first(where: { $0.id == row.id }) else {
                    throw AgentConversationStore.Failure(
                        message: "Stop ran, but the current conversation could not be found for settlement. Inspect the contact before another action.")
                }
                func answer(_ record: AgentConversationRecord, stopped: Bool, _ detail: String, status: String) throws -> JSONValue {
                    let held = record.stop.flatMap { stop in
                        stop.operationID == record.operationID && ["stopped", "released"].contains(stop.state) ? stop.state : nil
                    }
                    var own = try AgentStopped(stopped: stopped, detail: detail, stopState: held, queueCleared: cleared > 0 ? cleared : nil).fields()
                    own["status"] = .string(status)
                    if status == "ok" { own["effects"] = .string("occurred") } else if status == "no_change" { own["effects"] = .string("none") }
                    guard case .object(let thread) = lastSend(record, turn: turn, dataRoot: dataRoot) else { return .object(own) }
                    return .object(thread.merging(own) { _, new in new })
                }
                let acted = cleared > 0 ? "ok" : "no_change"
                if stoppedSend || stoppedOrReleased(current) {
                    return try answer(current, stopped: current.stop?.state == "stopped",
                        current.stop?.detail ?? "The reply finished before the stop landed.",
                        status: stoppedOrReleased(current) ? "ok" : acted)
                }
                if try !orphan && !replyInFlight(current, peer?.transport, dataRoot: dataRoot) {
                    let standing = "Nothing from \(name) is in flight on this conversation, so there was nothing to stop."
                    return try answer(current, stopped: false, standing + (cleared > 0 ? " The queued messages were withdrawn." : ""), status: acted)
                }
                if state == "stopping" {
                    return try answer(current, stopped: false, fields["detail"]?.stringValue ?? "The remote stop has not finished.", status: "stopping")
                }
                let detail: String
                let terminal: AgentConversationStop.Outcome
                if state == "stopped" { terminal = .stopped; detail = fields["detail"]?.nonblankString ?? "" }
                else if let ability = peer?.ability {
                    terminal = .released; detail = """
                        Your ability \(ability) already took the message and has no stop from here; this conversation no longer waits on it, and if \
                        \(name) answers, that still lands here.
                        """
                } else if [.desktop, .desktopChat].contains(peer?.transport) {
                    terminal = .released; detail = """
                        Local reply observation is no longer running. The message's remote outcome is unchanged; any answer stays in that chat.
                        """
                } else if orphan {
                    terminal = .released; detail = """
                        No send to \(name) runs here any more, so it ended; this conversation no \
                        longer waits on it, and anything \(name) answers still arrives.
                        """
                } else if try unsettledAttentionChecked(current, dataRoot: dataRoot) {
                    terminal = .released; detail = """
                        Its outcome is not known and \(name)'s route has no stop for it; this conversation no longer waits on it, and anything \
                        \(name) answers still arrives.
                        """
                } else if peer?.transport == .grokBot {
                    terminal = .released; detail = """
                        \(name) runs as a routine with no stop from here; this conversation no longer waits on it, and if it answers, that still \
                        arrives in the chat that asked.
                        """
                } else {
                    terminal = .cannotStop; detail = fields["detail"]?.nonblankString
                        ?? "\(name)'s route has no stop for a reply already handed over; it keeps working and its answer still arrives."
                }
                let saved = try store.update(id: current.id, operationID: latest.operationID) {
                    if stoppedOrReleased($0) || $0.phase == "ready" && !unboundChat($0) { return }
                    if orphan, $0.phase == "sending" || backgroundSend($0) {
                        $0.receipt = .object(["status": .string("cancelled"), "completed": .bool(false), "terminal": .bool(true)])
                    }
                    $0.stop = AgentConversationStop(outcome: terminal, operationID: latest.operationID, at: Date(), detail: detail)
                    if terminal != .cannotStop { $0.phase = "ready"; $0.automaticRead = false; $0.nextReadAt = nil }
                    if case .object(var receipt)? = $0.receipt {
                        receipt["detail"] = .string(detail)
                        if terminal == .stopped {
                            receipt["status"] = .string("cancelled"); receipt["completed"] = .bool(false); receipt["terminal"] = .bool(true)
                            if let task = fields["task"] { receipt["cancel_receipt"] = task }
                        }
                        $0.receipt = .object(receipt)
                    }
                }
                return try answer(saved, stopped: saved.stop?.state == "stopped", saved.stop?.detail ?? "The reply finished before the stop landed.",
                    status: stoppedOrReleased(saved) ? "ok" : saved.stop?.state == "cannot_stop" ? "cannot_stop" : acted)
            }
        } catch var failure as AgentConversationStore.Failure { failure.effects = .unknown; throw failure }
    }
}
