import MindCore
import MacNerves
import Foundation
import SenseCore
import NativeAgentCore
import PersistenceCore
// Blueprint: | `AgentConversationSession+Send.swift` | Admit and dispatch contact sends on the initiating turn and transport. |

extension AgentConversationSession {
    static func sendInConversation(turn: Turn, mac: MacOperationContext, conversation: AgentConversationContext,
        workspace: WorkspaceOperation, tool: String, args: [String: JSONValue], agent: String, name: String, peer: AgentPeerContact?,
        dot: Bool, label: String?, fresh: Bool, expectsValue: JSONValue?, fingerprint: String?,
        previous: AgentConversationRecord?, store: AgentConversationStore, scope: String, surface: String, dataRoot: URL,
        reservation: String?, continuingTurn: Turn?, waitSeconds: Int, perform: @escaping Dispatch) async throws -> JSONValue {
        var args = args
        var previous = previous
        if let row = previous, row.phase == "waiting", !fresh, reservation == nil, !backgroundSend(row),
           !row.automaticRead, row.readInput != nil {
            let refreshed = try await refresh(turn: turn, mac: mac, conversation: conversation, row, store: store, input: args, perform: perform)
            if let continuingTurn, refreshed.operationID != row.operationID {
                previous = try store.continuingSend(row.id, scope: scope, turn: continuingTurn, peer: peer)
            } else {
                previous = refreshed
            }
        }
        var supersedeWaiting = false
        if var row = previous, !fresh {
            let reserved = reservation != nil && row.queueReservation == reservation
            // The user's own send never queues behind a send held for the Mac: it goes now, and the held one stays held, behind it.
            let personNow = turn.userInitiatedSend?.matches(args) == true || turn.askedByUser
            if !reserved, try personNow ? inFlightAheadOfPerson(row, peer?.transport, dataRoot: dataRoot) : inFlight(row, peer?.transport,
                dataRoot: dataRoot) {
                if let queued = try queue(turn: turn, mac: mac, conversation: conversation, workspace: workspace, behind: row, name: name, peer: peer,
                    args: args, expectsReply: expectsValue, scope: scope, surface: surface, dataRoot: dataRoot, continuingTurn: continuingTurn,
                    perform: perform) {
                    return queued
                }
                let current = if let continuingTurn {
                    try store.continuingSend(row.id, scope: scope, turn: continuingTurn, peer: peer)
                } else {
                    try store.records().first(where: { $0.id == row.id })
                }
                guard let current else {
                    throw AgentConversationStore.Failure(message: "The conversation is missing after queue admission; nothing was sent.")
                }
                row = current
                previous = current
            }
            if row.phase == "waiting", (peer?.transport == .desktop || backgroundSend(row))
                    && !AgentConversationRunning.shared.routeWatching(row: row.id, operation: row.operationID) {
                supersedeWaiting = true
            } else if ["sending", "waiting"].contains(row.phase) {
                return notSent(name, label: row.label, """
                    The previous message has not settled. NativeAgent is preserving its state; open this conversation to see its available reply. \
                    No new message was sent.
                    """)
            }
            if row.conversationID == nil, row.receipt != nil, !confirmedNotSent(row),
               !agent.hasPrefix("bot:"), peer?.transport != .desktop, peer?.transport != .desktopChat,
               peer?.transport != .grokBot, peer?.ability == nil, !dot {
                return attention(name, label: row.label, """
                    This contact did not confirm a resumable conversation. Start a separate conversation explicitly rather than silently losing its \
                    context.
                    """)
            }
        }
        let carried = label == nil && !fresh && !agent.hasPrefix("bot:") && peer?.transport != .desktop && peer?.transport != .grokBot
            ? previous.flatMap { $0.scopeSessionID != scope && !($0.exchanges ?? []).isEmpty ? $0 : nil } : nil
        let replyRoute = turn.replyRoute?.stringFields
        let messageID = try protocolMessageID(args, peer: peer)
        let row = try store.begin(scopeSessionID: scope, agent: agent, name: name, label: label, record: fresh ? nil : previous?.id,
                                  fresh: fresh, sourceSurface: surface, fingerprint: fingerprint, replyRoute: replyRoute,
                                  message: args["text"]?.nonblankString,
                                  personInitiated: turn.userInitiatedSend?.matches(args) == true,
                                  supersedeWaiting: supersedeWaiting,
                                  expectsReply: expectsValue != .bool(false),
                                  reservation: reservation, messageID: messageID, steeredBy: turn.steeringStamp(),
                                  continuingTurn: continuingTurn, peer: peer)
        if let messageID { args["message_id"] = .string(messageID) }
        // A routine has one conversation, whichever chat asks; the send derives it, so none is carried.
        if let conversation = row.conversationID, !conversation.isEmpty,
           peer?.transport != .grokBot, !dot { args["conversation_id"] = .string(conversation) }
        if case .object(let receipt)? = row.receipt, receipt["needs_input"] == .bool(true),
           let task = receipt["task_id"] { args["task_id"] = task }
        args["expects_reply"] = .bool(row.awaitsReply)
        return noting(try await send(turn: turn, mac: mac, conversation: conversation, workspace: workspace, row, store: store, peer: peer,
            reservation: reservation, dataRoot: dataRoot,
                                    waitSeconds: waitSeconds, dispatch: perform) { [args] turn, conversation, mac in
            if let peer, let text = args["text"]?.nonblankString {
                try await ContactThread.attempt(.send(owner: peer.id, conversation: row.conversationID, text: text, sendID: row.operationID,
                    byPerson: row.personInitiated == true, turn: turn), dataRoot: dataRoot)
            }
            if let peer, let ability = peer.ability {
                return try await viaAbility(turn: turn, mac: mac, conversation: conversation, ability, peer: peer, row: row, args: args, dataRoot: dataRoot,
                    perform: perform)
            }
            return try await perform(tool, args, turn, conversation, mac)
        }, carried: carried)
    }

    private static func protocolMessageID(_ args: [String: JSONValue], peer: AgentPeerContact?) throws -> String? {
        if let supplied = args["message_id"] {
            guard case .string(let id) = supplied, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ToolFailureError("message_id must be a non-empty protocol message string.",
                    argumentPath: "message_id", effects: .none)
            }
            return id
        }
        return peer?.transport == .grokBot ? UUID().uuidString.lowercased() : nil
    }

    static func sendExact(turn: Turn, mac: MacOperationContext, conversation: AgentConversationContext, workspace: WorkspaceOperation, agent: String,
        peer: AgentPeerContact?, args: [String: JSONValue],
                                  surface: String, scope: String, continuingTurn: Turn?, dataRoot: URL, waitSeconds: Int,
                                  perform: @escaping Dispatch) async throws -> JSONValue {
        let store = AgentConversationStore(dataRoot: dataRoot)
        let replyRoute = turn.replyRoute?.stringFields
        let messageID = try protocolMessageID(args, peer: peer)
        let row = try store.begin(scopeSessionID: scope, agent: agent, name: peer?.name ?? agent,
            label: nil, record: nil, fresh: true, sourceSurface: surface,
            fingerprint: peer.map(AgentConversationStore.routeFingerprint), replyRoute: replyRoute,
            message: args["text"]?.nonblankString, personInitiated: turn.userInitiatedSend?.matches(args) == true,
            expectsReply: args["expects_reply"] != .bool(false), messageID: messageID, steeredBy: turn.steeringStamp(),
            continuingTurn: continuingTurn, peer: peer, exactConversation: args["conversation_id"]?.nonblankString)
        // An approval replay may run outside this send's live task context.
        var args = args
        if peer?.transport == .grokBot, let messageID { args["message_id"] = .string(messageID) }
        return try await send(turn: turn, mac: mac, conversation: conversation, workspace: workspace, row, store: store, peer: peer, reservation: nil,
            dataRoot: dataRoot,
                              waitSeconds: waitSeconds, dispatch: perform) { [args] turn, conversation, mac in
            if let peer, let text = args["text"]?.nonblankString {
                try await ContactThread.attempt(.send(owner: peer.id, conversation: args["conversation_id"]?.nonblankString, text: text,
                    sendID: row.operationID, byPerson: row.personInitiated == true, turn: turn), dataRoot: dataRoot)
            }
            return try await perform("agent_message", args, turn, conversation, mac)
        }
    }

    static func send(turn: Turn, mac: MacOperationContext, conversation: AgentConversationContext, workspace: WorkspaceOperation,
        _ row: AgentConversationRecord, store: AgentConversationStore, peer: AgentPeerContact?,
                             reservation: String?, dataRoot: URL, waitSeconds: Int = 0, dispatch: @escaping Dispatch,
                             perform: @escaping @Sendable (Turn, AgentConversationContext,
                                 MacOperationContext) async throws -> JSONValue) async throws -> JSONValue {
        let liveReply = AgentConversationDelivery.answersLive(peer: peer)
        let seconds = reservation == nil && liveReply ? waitSeconds : 0
        let deadline = Date().addingTimeInterval(Double(seconds))
        let running = AgentConversationRunning.shared
        var watching = seconds > 0
        if watching { running.watch(row.id) }
        defer {
            if watching { running.unwatch(row.id) }
            if seconds > 0 { HeldSends.publish(dataRoot: dataRoot) }
        }
        func releaseWait(_ original: JSONValue) async throws -> AgentConversationRecord {
            do { return try store.update(id: row.id, operationID: row.operationID, touch: false) {
                if $0.phase != "waiting", $0.phase != "sending", !heldReplyPending($0, dataRoot: dataRoot) {
                    $0.shownInline = $0.operationID + ":" + $0.phase
                    $0.automaticRead = false; $0.nextReadAt = nil
                    if $0.deliveryState == "delivering" { $0.deliveryState = nil }
                }
                running.unwatch(row.id)
                watching = false
            } } catch {
                throw await oweSettlement(error, turn: turn, stage: "release inline waiter", original: original,
                    row: row, store: store, dataRoot: dataRoot)
            }
        }
        let live = AgentConversationLiveTarget.record(row, dataRoot: dataRoot)
        let hub = AgentConversationLiveHub.shared
        await hub.begin(live, lane: peer?.transport.rawValue ?? (row.agent.hasPrefix("bot:") ? "bot" : row.agent))
        // Own the send in a separate task so cancellation reaches its lane-specific handler.
        let send = Task {
            try Task.checkCancellation()
            let receipt = try await perform(turn, conversation.live(live), mac)
            if Task.isCancelled { return receipt }
            return await AgentContactHealth.heal(receipt, row: row, dataRoot: dataRoot)
        }
        AgentConversationRunning.shared.begin(row: row.id, operation: row.operationID) { send.cancel() }
        if reservation == nil, let peer, liveReply || peer.ability != nil || [.acp, .mcpHost, .nativeAgent].contains(peer.transport) {
            AgentConversationWatches.begin(row: row.id, operation: row.operationID)
            var running: [String: JSONValue] = ["status": .string("waiting"), "sent": .null, "completed": .bool(false),
                "background_send": .bool(true), "delivery": .string("unconfirmed")]
            if let conversation = row.conversationID { running["conversation_id"] = .string(conversation) }
            AgentConversationRunning.shared.conclude(row: row.id, operation: row.operationID) {
                defer { AgentConversationWatches.end(row: row.id, operation: row.operationID) }
                do {
                    _ = try await conclude(turn: turn, mac: mac, conversation: conversation, workspace: workspace, send, row: row, store: store, peer: peer,
                        live: live,
                        reservation: nil, background: true, dataRoot: dataRoot, dispatch: dispatch)
                } catch { nativeLog("Background conversation settlement remains owed: %@", error.localizedDescription) }
            }
            let shown: AgentConversationRecord
            do {
                shown = try store.update(id: row.id, operationID: row.operationID) {
                    guard $0.phase == "sending" else { return }
                    $0.receipt = .object(running)
                    $0.phase = "waiting"
                    $0.automaticRead = false; $0.nextReadAt = nil; $0.selected = true; $0.shownInline = nil
                }
            } catch {
                throw await oweSettlement(error, turn: turn, stage: "publish waiting", original: .object(running),
                    row: row, store: store, dataRoot: dataRoot)
            }
            let current: AgentConversationRecord
            if watching {
                try await waitInline(row: row, store: store, until: deadline)
                // A held send's answer this wait returns reaches the turn in its tool result, said while it still watches; the news takes any it
                // does not.
                turn[HeldSends.Carries.self]?.take(row.operationID, turn: turn, dataRoot: dataRoot)
                current = try await releaseWait(.object(running))
            }
            else { current = shown }
            return messageReceipt(AgentConversationView.compact(AgentConversationView.view(current, details: false, dataRoot: dataRoot,
                includeHistory: false), row: current), live: liveReply)
        }
        let receipt = try await conclude(turn: turn, mac: mac, conversation: conversation, workspace: workspace, send, row: row, store: store, peer: peer,
            live: live,
                                         reservation: reservation, background: false, dataRoot: dataRoot, dispatch: dispatch)
        return messageReceipt(receipt, live: liveReply)
    }

    static func viaAbility(turn: Turn, mac: MacOperationContext, conversation: AgentConversationContext, _ ability: String, peer: AgentPeerContact,
        row: AgentConversationRecord,
                                   args: [String: JSONValue], dataRoot: URL, perform: Dispatch) async throws -> JSONValue {
        let recent = (row.exchanges ?? []).filter { $0.id != row.operationID }.suffix(6).map { exchange -> JSONValue in
            .object(["sent": exchange.prompt.map(JSONValue.string) ?? .null, "reply": exchange.reply.map(JSONValue.string) ?? .null])
        }
        var input: [String: JSONValue] = ["text": args["text"] ?? .null, "agent": .string("peer:" + peer.id), "name": .string(peer.name),
                                          "thread": .string(row.id), "exchange": .string(row.operationID), "recent": .array(recent)]
        var call: [String: JSONValue] = ["action": .string("authored." + ability), "args": .object(input)]
        for key in ["session_id", "__session_id"] { call[key] = args[key] }
        let run = try await perform("app", call, turn, conversation, mac)
        let reply = ToolResult(run)
        // An answer already settled during the run remains authoritative despite later run outcomes.
        if let reply = try AgentConversationStore(dataRoot: dataRoot).records().first(where: { $0.id == row.id })?
            .exchanges?.first(where: { $0.id == row.operationID })?.reply { return answered(peer, reply) }
        let status = run.objectValue?["status"]?.nonblankString ?? ""
        if readRefused(reply.payload) || AgentConversationRecord.approvalWaits(status) { return reply.payload }
        if [.failed, .refused, .cancelled, .timeout].contains(reply.outcome) {
            return .object(["status": .string("failed"), "agent": .string("peer:" + peer.id), "ability_run": reply.payload,
                "detail": .string("Your ability \(ability) did not take the message (ability_run says why); nothing landed from \(peer.name).")])
        }
        return .object(["status": .string("accepted"), "sent": .bool(true), "completed": .bool(false), "agent": .string("peer:" + peer.id),
            "detail": .string("Your ability \(ability) took it; \(peer.name)'s answer lands in this conversation when it comes.")])
    }
}
