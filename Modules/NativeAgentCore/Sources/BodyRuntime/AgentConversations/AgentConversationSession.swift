import MindCore
import MacNerves
import Foundation
import SenseCore
import NativeAgentCore
import PersistenceCore
// Blueprint: | `AgentConversationSession.swift` | Contact action dispatch and admitting the requested conversation operation. |

package enum AgentConversationSession {
    package typealias Dispatch = @Sendable (String, [String: JSONValue], Turn, AgentConversationContext, MacOperationContext) async throws -> JSONValue

    package static func dispatch(turn: Turn, mac: MacOperationContext, conversation: AgentConversationContext, workspace: WorkspaceOperation, tool: String,
        input: [String: JSONValue], surface: String,
                         scope: String, dataRoot: URL, reservation: String? = nil,
                         perform: @escaping Dispatch) async throws -> JSONValue {
        if tool == "agent_read" || tool == "agent_cancel", let id = input["job"]?.stringValue {
            return try await AgentJobs.answer(tool: tool, id: id, agent: input["agent"]?.stringValue, turn: turn, dataRoot: dataRoot)
        }
        var input = input
        if tool == "agent_read" || tool == "agent_cancel", input["agent"]?.stringValue == nil {
            guard tool == "agent_read", let id = input["conversation_id"]?.stringValue, let row = AgentConversationStore.conversation(id, scope: scope,
                in: try AgentConversationStore(dataRoot: dataRoot).records()) else {
                throw ToolFailureError("Name the agent whose conversation this is, or job for a job's id.", argumentPath: "agent", effects: .none)
            }
            input["agent"] = .string(row.agent)
        }
        if tool == "agent_message" {
            try AgentMessageFiles.admit(conversation: conversation, input: &input, dataRoot: dataRoot)
        }
        let wait: Int
        if tool == "agent_message" {
            switch input.removeValue(forKey: "wait_seconds") {
            case nil, .null?: wait = 20
            case .int(let seconds)? where (0...120).contains(seconds): wait = Int(seconds)
            default:
                throw ToolFailureError("wait_seconds must be an integer from 0 to 120 (default 20).",
                    argumentPath: "wait_seconds", effects: .none)
            }
        } else { wait = 0 }
        let result: JSONValue
        do {
            result = try await dispatchConversation(turn: turn, mac: mac, conversation: conversation, workspace: workspace, tool: tool, input: input,
                surface: surface, scope: scope,
                dataRoot: dataRoot, reservation: reservation, waitSeconds: wait, perform: perform)
        } catch let stale as AgentConversationStore.StaleSend {
            return staleSendReceipt(stale, turn: turn, conversation: conversation, dataRoot: dataRoot)
        }
        if tool == "agent_read", input["exchange"]?.nonblankString != nil { return result }
        if tool == "agent_read", !readRefused(result), case .object(var fields) = result,
           fields["status"] != .string("unavailable"), fields["state"] != .string("unknown_contact"),
           !["failed", "error", "refused", "not_found"].contains(fields["status"]?.nonblankString ?? "") || fields["thread_id"] != nil {
            if case .object(let history)? = fields["session_history"], history["status"] == .string("unavailable") {
                fields["status"] = .string("unavailable")
                return .object(fields)
            }
            fields["execution"] = .string("executed")
            fields["effect"] = .string("none")
            try await graphEntity(of: fields["agent_id"]?.nonblankString ?? input["agent"]?.nonblankString, dataRoot: dataRoot, into: &fields)
            return .object(fields)
        }
        guard tool == "agent_message" else { return result }
        let agent = input["agent"]?.nonblankString ?? ""
        let peer = try AgentPeerStore(dataRoot: dataRoot).list().first {
            "peer:" + $0.id == agent || ($0.handles ?? []).contains(agent)
        }
        return messageReceipt(result, live: AgentConversationDelivery.answersLive(peer: peer))
    }

    private static func graphEntity(of agent: String?, dataRoot: URL, into fields: inout [String: JSONValue]) async throws {
        guard let agent, agent.hasPrefix("peer:") else { return }
        let peers = try AgentPeerStore(dataRoot: dataRoot).list()
        let route = peers.first { "peer:" + $0.id == agent }
        let owner = route?.who.flatMap { who in peers.contains { $0.id == who } ? who : nil }
        let contact = owner.map { "peer:" + $0 } ?? agent
        do {
            guard try await KnowledgeGraphStore.contactEntityFromMemoryV2(
                memoryDir: dataRoot.appendingPathComponent("memory", isDirectory: true), contactID: contact) != nil else { return }
            fields["graph_entity"] = .string("page:knowledge/contact:" + contact)
        } catch KnowledgeGraphSQLiteLoadError.databaseMissing {
            return
        } catch {
            fields["graph_entity_unavailable"] = .string("The graph could not be read for this contact: " + String(describing: error))
        }
    }

    private static func dispatchConversation(turn: Turn, mac: MacOperationContext, conversation: AgentConversationContext, workspace: WorkspaceOperation,
        tool: String, input: [String: JSONValue], surface: String,
                         scope: String, dataRoot: URL, reservation: String?, waitSeconds: Int,
                         perform: @escaping Dispatch) async throws -> JSONValue {
        let options = try conversationArguments(tool: tool, input: input)
        let (args, label, fresh) = (options.args, options.label, options.fresh)
        guard let agent = args["agent"]?.nonblankString else { return try await perform(tool, args, turn, conversation, mac) }
        if tool == "agent_message", HelperContact.matches(conversation: conversation, args) {
            if fresh || label != nil {
                throw AgentConversationStore.Failure(message: """
                    This contact owns one persistent conversation through its saved route. Continue that conversation; a separate thread is not \
                    supported by this adapter.
                    """)
            }
            return try await perform(tool, args, turn, conversation, mac)
        }
        let peers = try AgentPeerStore(dataRoot: dataRoot).list()
        let peer = peers.first { "peer:" + $0.id == agent }
        // Authored ability routes must not take built-in shortcuts.
        let builtIn = peer?.ability == nil
        let dot = builtIn && peer.map(ChatGPTDotIPCTransport.owns) == true
        if dot, fresh {
            throw AgentConversationStore.Failure(
                message: "Dot has one conversation; new_conversation:true is not supported. Continue Dot's current conversation.")
        }
        // The ChatGPT route owns its own session, bypassing the exchange queue.
        if dot, tool == "agent_message" { return try await perform(tool, args, turn, conversation, mac) }
        let bots = try BotDefinitionStore(dataRoot: dataRoot).list()
        let botName = bots.first { "bot:" + $0.id.uuidString.lowercased() == agent.lowercased() }?.name
        if peer == nil, botName == nil {
            return unknownContact(agent, contacts: peers.map { ("peer:" + $0.id, $0.name) }
                + bots.map { ("bot:" + $0.id.uuidString.lowercased(), $0.name) })
        }
        return try await dispatchKnownConversation(turn: turn, mac: mac, conversation: conversation, workspace: workspace, tool: tool,
            options: options, agent: agent, peer: peer, botName: botName, dot: dot, surface: surface, scope: scope, dataRoot: dataRoot,
            reservation: reservation, waitSeconds: waitSeconds, perform: perform)
    }

    private struct ConversationArguments {
        let args: [String: JSONValue]
        let label: String?
        let clearQueue: Bool
        let historyBefore: String?
        let historyExchange: String?
        let fresh: Bool
        let expectsValue: JSONValue?
    }

    private static func conversationArguments(tool: String, input: [String: JSONValue]) throws -> ConversationArguments {
        var args = input.filter { $0.value != .null }
        let label = args.removeValue(forKey: "conversation")?.nonblankString
        let clearQueue = args.removeValue(forKey: "clear_queue") == .bool(true)
        let historyBefore = args.removeValue(forKey: "history_before")?.nonblankString
        let historyExchange = args.removeValue(forKey: "history_exchange")?.nonblankString
        if historyBefore != nil || historyExchange != nil {
            guard tool == "agent_read", args["details"] != .bool(true), !agentIsBot(args),
                  historyBefore == nil || historyExchange == nil,
                  [historyBefore, historyExchange].compactMap({ $0 }).allSatisfy(ContactThread.isMessageID) else {
                throw AgentConversationStore.Failure(message: "Choose one offered session-history page or message. This only reads the conversation.")
            }
        }
        let freshValue = args.removeValue(forKey: "new_conversation")
        if let freshValue, case .bool = freshValue {} else if freshValue != nil {
            throw AgentConversationStore.Failure(message: "new_conversation must be true or false.")
        }
        let fresh = freshValue == .bool(true)
        // Answer demand is local record state, never peer input.
        let expectsValue = args.removeValue(forKey: "expects_reply")
        if let expectsValue, case .bool = expectsValue {} else if expectsValue != nil {
            throw AgentConversationStore.Failure(message: "expects_reply must be true or false.")
        }
        return ConversationArguments(args: args, label: label, clearQueue: clearQueue, historyBefore: historyBefore,
                                     historyExchange: historyExchange, fresh: fresh, expectsValue: expectsValue)
    }

    private static func dispatchKnownConversation(turn: Turn, mac: MacOperationContext, conversation: AgentConversationContext,
        workspace: WorkspaceOperation, tool: String, options: ConversationArguments, agent: String, peer: AgentPeerContact?, botName: String?,
        dot: Bool, surface: String, scope: String, dataRoot: URL, reservation: String?, waitSeconds: Int,
        perform: @escaping Dispatch) async throws -> JSONValue {
        var args = options.args
        var label = options.label
        let (clearQueue, historyBefore, historyExchange, fresh, expectsValue) =
            (options.clearQueue, options.historyBefore, options.historyExchange, options.fresh, options.expectsValue)
        let continuingTurn: Turn? = tool == "agent_message" && reservation == nil && turn.userInitiatedSend?.matches(args) != true
            ? turn : nil
        let store = AgentConversationStore(dataRoot: dataRoot)
        if tool == "agent_read", let exchange = args["exchange"]?.nonblankString {
            do {
                let row = try store.records(reconcilingApprovals: false).first {
                    $0.id == label && $0.agent == agent && ($0.exchanges?.contains(where: { $0.id == exchange }) == true
                        || $0.queued?.contains(where: { $0.id == exchange }) == true)
                }
                return AgentConversationView.readMessage(row, id: exchange, dataRoot: dataRoot)
            } catch {
                return AgentConversationView.readMessage(nil, id: exchange, dataRoot: dataRoot, detail: error.localizedDescription)
            }
        }
        if tool == "agent_read", !conversation.isInternalRead, label == nil, historyBefore == nil, historyExchange == nil,
           let read = retainedProtocolRead(peer: peer, agent: agent, args: args, store: store, dataRoot: dataRoot) {
            return read
        }
        let records = Result { try store.records(reconcilingApprovals: continuingTurn == nil) }
        if tool == "agent_cancel", let label, UUID(uuidString: label) != nil {
            // A mounted flight supplies its exact record identity and original scope. A missing/moved record is not a label for another thread.
            guard let exact = try records.get().first(where: { $0.id == label && $0.agent == agent }),
                  exact.scopeSessionID == scope else {
                throw AgentConversationStore.Failure(
                    message: "The displayed conversation is unavailable in its original chat. No other conversation was stopped.")
            }
        }
        let pinned = named(label, agent: agent, scope: scope, rows: (try? records.get()) ?? [])
        label = pinned.label
        let listing: Set<String> = ["page_size", "page_token", "context_id", "status", "history_length", "include_artifacts", "status_timestamp_after"]
        if args.keys.contains(where: listing.contains),
           peer?.transport != .a2a {
            args = args.filter { !listing.contains($0.key) }
        }
        // limit/offset page nothing on a contact's route without an exact message or task; they mean "show me the recent talk".
        if !dot, agent.hasPrefix("peer:"), args["message_id"]?.nonblankString == nil, args["task_id"]?.nonblankString == nil {
            args.removeValue(forKey: "limit"); args.removeValue(forKey: "offset")
        }
        if !dot, tool == "agent_message" || tool == "agent_read", label == nil, !fresh, let conversation = args["conversation_id"]?.nonblankString,
           args["message_id"]?.nonblankString == nil, args["task_id"]?.nonblankString == nil {
            let rows = (try? records.get()) ?? []
            label = rows.filter { $0.agent == agent && [$0.conversationID, $0.id, $0.label].contains(conversation) }
                .sorted { $0.updatedAt > $1.updatedAt }.first { row in
                    (try? store.find(scopeSessionID: scope, agent: agent, label: row.label, in: rows))?.id == row.id
                }?.label
            if label != nil { args.removeValue(forKey: "conversation_id") }
        }
        if !dot, tool == "agent_cancel", label == nil, let message = args["message_id"]?.nonblankString {
            let rows = (try? records.get()) ?? []
            label = rows.filter { $0.agent == agent && ($0.queued ?? []).contains { $0.id == message && $0.waitingForMac == true } }
                .sorted { $0.updatedAt > $1.updatedAt }.first { row in
                    (try? store.find(scopeSessionID: scope, agent: agent, label: row.label, in: rows))?.id == row.id
                }?.label
            if label != nil { args.removeValue(forKey: "message_id") }
        }
        let advanced: Set<String> = ["conversation_id", "message_id", "task_id", "page_size", "page_token", "context_id", "status", "history_length",
            "include_artifacts", "status_timestamp_after", "limit", "offset"]
        if !dot, reservation == nil, args.contains(where: { advanced.contains($0.key) && $0.value != .string("")
            && !(tool == "agent_read" && label != nil && ["limit", "offset"].contains($0.key)) }) {
            if tool == "agent_read", label != nil, let row = try pinned.record ?? store.find(scopeSessionID: scope, agent: agent, label: label, in: records.get()),
               [nil, row.conversationID].contains(args["conversation_id"]?.nonblankString) {
                args["conversation_id"] = row.conversationID.map(JSONValue.string); label = nil
            }
            guard label == nil, !fresh, historyBefore == nil, historyExchange == nil else { throw AgentConversationStore.Failure(
                message: "Choose either a conversation name or exact protocol identifiers, not both.") }
            if tool == "agent_message" {
                var exactArgs = args
                exactArgs["expects_reply"] = expectsValue
                return try await sendExact(turn: turn, mac: mac, conversation: conversation, workspace: workspace, agent: agent, peer: peer,
                    args: exactArgs, surface: surface, scope: scope, continuingTurn: continuingTurn,
                                           dataRoot: dataRoot, waitSeconds: waitSeconds, perform: perform)
            }
            let exact = try await perform(tool, args, turn, conversation, mac)
            if tool == "agent_read" {
                consumeRead(exact, turn: turn, peer: peer, message: args["message_id"]?.nonblankString, scope: scope, conversation: conversation, dataRoot: dataRoot)
            }
            return exact
        }
        let name = peer?.name ?? botName ?? agent.capitalized
        let fingerprint = peer.map(AgentConversationStore.routeFingerprint)
        // A history locator names committed words, not the current transport operation. Reading it must never depend on refreshing that operation.
        if tool == "agent_read", historyBefore != nil || historyExchange != nil {
            guard !fresh else { throw AgentConversationStore.Failure(message: "Start a new conversation by sending its first message.") }
            return AgentConversationHistoryView.adding(to: .object([
                "status": .string("read"), "agent": .string(name), "agent_id": .string(agent)
            ]), agent: agent, name: name, before: historyBefore, exchange: historyExchange, dataRoot: dataRoot)
        }
        if dot, tool == "agent_read" {
            return try await perform(tool, args, turn, conversation, mac)
        }
        if fresh, agent.hasPrefix("bot:") || peer?.transport == .desktop || peer?.transport == .grokBot {
            return attention(name, label: label ?? "Main", """
                This contact owns one persistent conversation through its saved route. Continue that conversation; a separate thread is not \
                supported by this adapter.
                """)
        }
        if agent.hasPrefix("bot:"), let label, label != "Main" {
            return attention(name, label: label, """
                This helper has one continuous conversation. Omit the conversation label to continue it; a different label cannot create an \
                independent discussion for this bot.
                """)
        }
        var previous = try pinned.record ?? store.find(scopeSessionID: scope, agent: agent, label: label, in: records.get())
        if !fresh, let continuingTurn, let row = previous {
            previous = try store.continuingSend(row.id, scope: scope, turn: continuingTurn, peer: peer)
        }
        if let row = previous, !AgentConversationStore.sameRoute(row.peerRouteFingerprint, peer) {
            guard tool == "agent_message", fresh else {
                return attention(name, label: row.label,
                    "The contact's connection changed. Start a separate conversation explicitly; this conversation has been preserved.")
            }
        }
        if tool == "agent_cancel" {
            guard !fresh else { throw AgentConversationStore.Failure(message: "A stop applies to an existing conversation.") }
            return try await cancel(turn: turn, mac: mac, conversation: conversation, previous, name: name, peer: peer, clearQueue: clearQueue, args: args,
                                    store: store, dataRoot: dataRoot, perform: perform)
        }
        if tool == "agent_read" {
            guard !fresh else { throw AgentConversationStore.Failure(message: "Start a new conversation by sending its first message.") }
            if agent.hasPrefix("bot:") {
                return AgentConversationView.withQueue(try await perform(tool, args, turn, conversation, mac), row: previous)
            }
            if peer?.transport == .grokBot, args["details"] != .bool(true), historyBefore == nil, historyExchange == nil {
                return try await routineRead(turn: turn, mac: mac, conversation: conversation, workspace: workspace, agent: agent, name: name, peer: peer,
                    row: previous, store: store, args: args,
                                             scope: scope, dataRoot: dataRoot, perform: perform)
            }
            guard let row = previous else {
                let result: JSONValue = .object(["agent": .string(name), "agent_id": .string(agent),
                    "status": .string("no_history"), "state": .string("no_history"),
                    "detail": .string("No conversation history with this contact. Send your first message to start one.")])
                let history = AgentConversationHistoryView.adding(to: result, agent: agent, name: name,
                    before: historyBefore, exchange: historyExchange, dataRoot: dataRoot)
                guard case .object(var fields) = history, case .object(let scrollback)? = fields["session_history"],
                      case .array(let messages)? = scrollback["messages"], !messages.isEmpty else { return history }
                fields["status"] = .string("read"); fields["state"] = .string("ready")
                fields.removeValue(forKey: "detail")
                return .object(fields)
            }
            let refreshed = try await refresh(turn: turn, mac: mac, conversation: conversation, row, store: store, input: args, perform: perform)
            let readView = AgentConversationView.view(refreshed, details: args["details"] == .bool(true), read: true, dataRoot: dataRoot,
                        historyBefore: historyBefore, historyExchange: historyExchange, includeHistory: conversation.returnsHistory)
            consumeRead(readView, turn: turn, peer: peer, message: refreshed.readInput?["message_id"]?.nonblankString, scope: scope, conversation: conversation,
                            dataRoot: dataRoot)
            return readView
        }
        guard tool == "agent_message" else { return try await perform(tool, args, turn, conversation, mac) }
        return try await sendInConversation(turn: turn, mac: mac, conversation: conversation, workspace: workspace, tool: tool, args: args,
            agent: agent, name: name, peer: peer, dot: dot, label: label, fresh: fresh, expectsValue: expectsValue, fingerprint: fingerprint,
            previous: previous, store: store, scope: scope, surface: surface, dataRoot: dataRoot, reservation: reservation,
            continuingTurn: continuingTurn, waitSeconds: waitSeconds, perform: perform)
    }

}
