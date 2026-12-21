import MindCore
import MacNerves
import Foundation
import SenseCore
import NativeAgentCore
import PersistenceCore
// Blueprint: | `AgentConversationSession.swift` | Contact admission, single-conversation limits and receipts from the route used for dispatch |

package enum AgentConversationSession {
    package typealias Dispatch = @Sendable (String, [String: JSONValue], Turn, AgentConversationContext, MacOperationContext) async throws -> JSONValue
    private typealias InferredConversation = (rows: [AgentConversationRecord], record: Result<AgentConversationRecord?, Error>)

    package static func dispatch(turn: Turn, mac: MacOperationContext, conversation: AgentConversationContext, workspace: WorkspaceOperation, tool: String,
        input: [String: JSONValue], surface: String,
                         scope: String, dataRoot: URL, reservation: String? = nil,
                         perform: @escaping Dispatch) async throws -> JSONValue {
        if tool == "agent_read", let ids = input["await_jobs"], ids != .null {
            return try await AgentJobs.awaitEnd(ids, input: input, turn: turn, session: scope, dataRoot: dataRoot)
        }
        if tool == "agent_read" || tool == "agent_cancel", let id = input["job"]?.stringValue {
            if tool == "agent_read" { try AgentReadArgs.validateListing(input, peer: nil) }
            return try await AgentJobs.answer(tool: tool, id: id, agent: input["agent"]?.stringValue, turn: turn, dataRoot: dataRoot)
        }
        var input = input
        let inferred: InferredConversation?
        if tool == "agent_read" || tool == "agent_cancel", input["agent"]?.stringValue == nil, let exchange = input["exchange"]?.nonblankString,
           let contact = HeldSends(dataRoot: dataRoot).read(exchange).sent?.contact {
            input["agent"] = .string(contact)
            inferred = nil
        } else if tool == "agent_read" || tool == "agent_cancel", input["agent"]?.stringValue == nil {
            let store = AgentConversationStore(dataRoot: dataRoot)
            let inferredRead = try (tool == "agent_read" ? input["conversation_id"]?.stringValue : nil).map { id in
                let rows = try store.records()
                return (rows: rows, selection: store.selectConversationID(id, scope: scope, agent: nil, in: rows))
            }
            guard let inferredRead, let agent = inferredRead.selection.agent else {
                throw ToolFailureError("Name the agent whose conversation this is, or job for a job's id.", argumentPath: "agent", effects: .none)
            }
            input["agent"] = .string(agent)
            inferred = (inferredRead.rows, inferredRead.selection.record)
        } else { inferred = nil }
        if tool == "agent_message" {
            try AgentMessageFiles.admit(conversation: conversation, input: &input, dataRoot: dataRoot)
        }
        let wait: Int?
        if tool == "agent_message" {
            switch input.removeValue(forKey: "wait_seconds") {
            case nil, .null?: wait = nil
            case .int(let seconds)? where (0...120).contains(seconds): wait = Int(seconds)
            default:
                throw ToolFailureError("wait_seconds must be an integer from 0 to 120; omit it for this contact's default.",
                    argumentPath: "wait_seconds", effects: .none)
            }
        } else { wait = 0 }
        let result: JSONValue
        do {
            result = try await dispatchConversation(turn: turn, mac: mac, conversation: conversation, workspace: workspace, tool: tool, input: input,
                surface: surface, scope: scope,
                dataRoot: dataRoot, reservation: reservation, waitSeconds: wait, inferred: inferred, perform: perform)
        } catch let stale as AgentConversationStore.StaleSend {
            return staleSendReceipt(stale, turn: turn, conversation: conversation, dataRoot: dataRoot)
        }
        if tool == "agent_read", case .object(let fields) = result {
            let listed = fields["session_history"]?.objectValue?["held_answers"]?.arrayValue ?? []
            let shown = [fields["held_answer"]] + listed.map { $0.objectValue?["held_answer"] }
            turn[HeldSends.Carries.self]?.read(shown.compactMap { $0?.nonblankString }, turn: turn)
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
        return result
    }

    static func singleConversation(_ peer: AgentPeerContact, dot: Bool) -> Bool {
        peer.transport == .desktop || peer.transport == .grokBot || (dot && peer.ability == nil)
    }

    private static func separateThreadRefused(_ name: String, label: String?) -> JSONValue {
        .object(["agent": .string(name), "conversation": .string(label ?? "Main"),
            "status": .string("refused"), "reason": .string("single_conversation"), "state": .string("attention"),
            "execution": .string("not_run"), "effects": .string("none"), "sent": .bool(false), "terminal": .bool(true),
            "detail": .string("Nothing was sent. This contact has one conversation. Omit new_conversation and conversation only if continuing it is intended.")])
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
                         scope: String, dataRoot: URL, reservation: String?, waitSeconds: Int?, inferred: InferredConversation?,
                         perform: @escaping Dispatch) async throws -> JSONValue {
        let options = try conversationArguments(tool: tool, input: input)
        let (args, label, fresh) = (options.args, options.label, options.fresh)
        guard let agent = args["agent"]?.nonblankString else { return try await perform(tool, args, turn, conversation, mac) }
        if tool == "agent_message", HelperContact.matches(conversation: conversation, args) {
            guard turn.userInitiatedSend?.replacement(for: args) == nil else { throw AgentConversationStore.Failure.movedOn }
            if fresh || label != nil { return separateThreadRefused(agent, label: label) }
            return messageReceipt(try await perform(tool, args, turn, conversation, mac), live: false)
        }
        let peers = try AgentPeerStore(dataRoot: dataRoot).list()
        let peer = peers.first { "peer:" + $0.id == agent }
        let dot = peer?.ability == nil && peer.map(ChatGPTDotIPCTransport.owns) == true
        if dot, fresh { return separateThreadRefused(peer?.name ?? agent, label: label) }
        if dot, tool == "agent_message" {
            guard turn.userInitiatedSend?.replacement(for: args) == nil else { throw AgentConversationStore.Failure.movedOn }
            return messageReceipt(try await perform(tool, args, turn, conversation, mac), live: false)
        }
        let bots = try peer == nil ? BotDefinitionStore(dataRoot: dataRoot).list() : []
        let botName = bots.first { "bot:" + $0.id.uuidString.lowercased() == agent.lowercased() }?.name
        if peer == nil, botName == nil {
            let result = unknownContact(agent, contacts: peers.map { ("peer:" + $0.id, $0.name) }
                + bots.map { ("bot:" + $0.id.uuidString.lowercased(), $0.name) })
            return tool == "agent_message" ? messageReceipt(result, live: false) : result
        }
        if peer != nil, reservation == nil, !conversation.isInternalRead, !conversation.dryRun,
           tool == "agent_read" || tool == "agent_message" {
            await HeldSends(dataRoot: dataRoot).reviewSilence(contact: agent)
        }
        let live = tool == "agent_message" && AgentConversationDelivery.answersLive(peer: peer)
        let result = try await dispatchKnownConversation(turn: turn, mac: mac, conversation: conversation, workspace: workspace, tool: tool,
            options: options, agent: agent, peer: peer, botName: botName, dot: dot, surface: surface, scope: scope, dataRoot: dataRoot,
            reservation: reservation, waitSeconds: waitSeconds, inferred: inferred, perform: perform)
        return tool == "agent_message" ? messageReceipt(result, live: live) : result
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
        let expectsValue = args.removeValue(forKey: "expects_reply")
        if let expectsValue, case .bool = expectsValue {} else if expectsValue != nil {
            throw AgentConversationStore.Failure(message: "expects_reply must be true or false.")
        }
        return ConversationArguments(args: args, label: label, clearQueue: clearQueue, historyBefore: historyBefore,
                                     historyExchange: historyExchange, fresh: fresh, expectsValue: expectsValue)
    }

    private static func dispatchKnownConversation(turn: Turn, mac: MacOperationContext, conversation: AgentConversationContext,
        workspace: WorkspaceOperation, tool: String, options: ConversationArguments, agent: String, peer: AgentPeerContact?, botName: String?,
        dot: Bool, surface: String, scope: String, dataRoot: URL, reservation: String?, waitSeconds: Int?,
        inferred: InferredConversation?, perform: @escaping Dispatch) async throws -> JSONValue {
        var args = options.args
        if tool == "agent_read", peer?.transport != .a2a, let asked = args[AgentReadArgs.historyLengthField.name],
           case .int(let count) = asked, count >= 1 {
            args[AgentReadArgs.historyLengthField.name] = nil
            if args[AgentReadArgs.limitField.name] ?? .null == .null { args[AgentReadArgs.limitField.name] = .int(min(count, 100)) }
        }
        if tool == "agent_read" { try AgentReadArgs.validateListing(args, peer: peer) }
        var label = options.label
        let (clearQueue, historyBefore, historyExchange, fresh, expectsValue) =
            (options.clearQueue, options.historyBefore, options.historyExchange, options.fresh, options.expectsValue)
        let continuingTurn: Turn? = tool == "agent_message" && reservation == nil && turn.userInitiatedSend?.matches(args) != true
            ? turn : nil
        let store = AgentConversationStore(dataRoot: dataRoot)
        if tool == "agent_read", let exchange = args["exchange"]?.nonblankString {
            let read: JSONValue
            let selectors = args.filter { ["conversation_id", "message_id", "task_id"].contains($0.key) && $0.value != .null && $0.value != .string("") }
            do {
                let known = try store.records(reconcilingApprovals: false).filter { $0.agent == agent }
                let exact = known.filter { $0.id == label }
                let rows = label.map { name in
                    exact.isEmpty ? known.filter { $0.label.caseInsensitiveCompare(name) == .orderedSame } : exact
                } ?? known
                let ids = rows.flatMap { ($0.exchanges?.map(\.id) ?? []) + ($0.queued?.map(\.id) ?? []) }
                let prefixed = Set(ids.filter { $0.hasPrefix(exchange) })
                let full = ids.contains(exchange) ? exchange : (prefixed.count == 1 ? prefixed.first ?? exchange : exchange)
                let held = store.held.read(full)
                let tracked = held.sent.flatMap { $0.contact == agent ? $0 : nil }
                let row = rows.first { row in
                    if let owner = tracked?.row { return row.id == owner }
                    return row.exchanges?.contains(where: { $0.id == full }) == true || row.queued?.contains(where: { $0.id == full }) == true
                }
                if tracked != nil {
                    guard label == nil || row != nil, selectors.allSatisfy({ key, value in
                        key == "conversation_id" ? row?.conversationID.map(JSONValue.string) == value : row?.readInput?[key] == value
                    }) else {
                        throw AgentConversationStore.Failure(message: "This held exchange does not match the requested conversation.")
                    }
                }
                read = AgentConversationView.readMessage(row, id: full, agent: agent, dataRoot: dataRoot, held: held)
            } catch {
                if label != nil || !selectors.isEmpty { throw error }
                read = AgentConversationView.readMessage(nil, id: exchange, agent: agent, dataRoot: dataRoot, detail: error.localizedDescription)
            }
            if case .string(let send)? = read.objectValue?["held_answer"] { turn[HeldSends.Carries.self]?.take(send, turn: turn, dataRoot: dataRoot) }
            return read
        }
        if tool == "agent_read", !conversation.isInternalRead, label == nil, historyBefore == nil, historyExchange == nil,
           let read = retainedProtocolRead(peer: peer, agent: agent, args: args, store: store, dataRoot: dataRoot) {
            return read
        }
        let records = Result { try inferred?.rows ?? store.records(reconcilingApprovals: continuingTurn == nil) }
        if tool == "agent_cancel", let exchange = args["exchange"]?.nonblankString {
            return try await withdraw(exchange, agent: agent, name: peer?.name ?? botName ?? agent, peer: peer, label: label, scope: scope,
                rows: records.get(), store: store)
        }
        let late = try tool == "agent_message" && waitSeconds == nil && reservation == nil && expectsValue != .bool(false)
            && turn.userInitiatedSend?.matches(args) != true && lateToAnswer(peer, rows: records.get(), dataRoot: dataRoot)
        let wait = late ? admissionWaitSeconds : waitSeconds ?? defaultWaitSeconds
        if tool == "agent_cancel", let label, UUID(uuidString: label) != nil {
            guard let exact = try records.get().first(where: { $0.id == label && $0.agent == agent }),
                  exact.scopeSessionID == scope else {
                throw AgentConversationStore.Failure(
                    message: "The displayed conversation is unavailable in its original chat. No other conversation was stopped.")
            }
        }
        var pinned = named(label, agent: agent, scope: scope, rows: (try? records.get()) ?? [])
        if tool == "agent_message", reservation == nil, let resend = turn.userInitiatedSend?.replacement(for: args) {
            guard let exact = try records.get().first(where: { $0.id == resend.record && $0.agent == agent }) else {
                throw AgentConversationStore.Failure.movedOn
            }
            _ = try exact.heldForResend(resend.item)
            pinned = (exact.label, exact)
        }
        label = pinned.label
        if tool != "agent_read", peer?.transport != .a2a, AgentReadArgs.hasListingFilters(args) {
            args = args.filter { AgentReadArgs.listingFields[$0.key] == nil }
        }
        var historyOffset = 0
        if historyExchange != nil, let offset = args.removeValue(forKey: "offset") {
            guard let bytes = offset.exactIntegerValue, bytes >= 0 else {
                throw AgentConversationStore.Failure(message: "Use the nonnegative byte offset returned with that message.")
            }
            historyOffset = bytes
        }
        var recent = 8
        if !dot, agent.hasPrefix("peer:"), args["message_id"]?.nonblankString == nil, args["task_id"]?.nonblankString == nil {
            if let asked = args.removeValue(forKey: "limit")?.exactIntegerValue { recent = max(1, asked) }
            args.removeValue(forKey: "offset")
        }
        if !dot, tool == "agent_message" || tool == "agent_read", label == nil, !fresh, let conversation = args["conversation_id"]?.nonblankString,
           args["message_id"]?.nonblankString == nil, args["task_id"]?.nonblankString == nil {
            let rows = try records.get()
            let selection = inferred?.record ?? store.selectConversationID(conversation, scope: scope, agent: agent, in: rows).record
            if let row = try selection.get() {
                pinned = (row.label, row)
                label = row.label
                args.removeValue(forKey: "conversation_id")
            }
        }
        if !dot, tool == "agent_cancel", label == nil, let message = args["message_id"]?.nonblankString {
            let rows = (try? records.get()) ?? []
            label = rows.filter { $0.agent == agent && ($0.queued ?? []).contains { $0.id == message && $0.waitingForMac == true } }
                .sorted { $0.updatedAt > $1.updatedAt }.first { row in
                    (try? store.find(scopeSessionID: scope, agent: agent, label: row.label, in: rows))?.id == row.id
                }?.label
            if label != nil { args.removeValue(forKey: "message_id") }
        }
        let advanced: Set<String> = ["conversation_id", "message_id", "task_id", "limit", "offset"]
        let listing = tool == "agent_read" && AgentReadArgs.hasListingFilters(args)
        if !dot, reservation == nil, listing || args.contains(where: {
            (advanced.contains($0.key) || (tool != "agent_read" && AgentReadArgs.listingFields[$0.key] != nil)) && $0.value != .string("")
                && !(tool == "agent_read" && label != nil && ["limit", "offset"].contains($0.key))
        }) {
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
                                           dataRoot: dataRoot, waitSeconds: wait, late: late, perform: perform)
            }
            let exact = try await perform(tool, args, turn, conversation, mac)
            if tool == "agent_read" {
                consumeRead(exact, turn: turn, peer: peer, message: args["message_id"]?.nonblankString, scope: scope, conversation: conversation, dataRoot: dataRoot)
            }
            return exact
        }
        let name = peer?.name ?? botName ?? agent.capitalized
        let fingerprint = peer.map(AgentConversationStore.routeFingerprint)
        if tool == "agent_read", historyBefore != nil || historyExchange != nil {
            guard !fresh else { throw AgentConversationStore.Failure(message: "Start a new conversation by sending its first message.") }
            return AgentConversationHistoryView.adding(to: .object([
                "status": .string("read"), "agent": .string(name), "agent_id": .string(agent)
            ]), agent: agent, name: name, before: historyBefore, exchange: historyExchange, offset: historyOffset, limit: recent, dataRoot: dataRoot)
        }
        if dot, tool == "agent_read" {
            return try await perform(tool, args, turn, conversation, mac)
        }
        if fresh, agent.hasPrefix("bot:") || peer.map({ singleConversation($0, dot: dot) }) == true {
            return separateThreadRefused(name, label: label)
        }
        if agent.hasPrefix("bot:"), let label, label != "Main" {
            return separateThreadRefused(name, label: label)
        }
        var previous = try pinned.record ?? store.find(scopeSessionID: scope, agent: agent, label: label, in: records.get())
        if !fresh, let continuingTurn, let row = previous {
            previous = try store.continuingSend(row.id, scope: scope, turn: continuingTurn, peer: peer)
        }
        if let row = previous, !AgentConversationStore.sameRoute(row.peerRouteFingerprint, peer) {
            guard tool == "agent_message", fresh else {
                return attention(name, label: row.label,
                    AgentConversationStore.routeChanged)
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
                                             scope: scope, dataRoot: dataRoot, recent: recent, perform: perform)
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
                        historyBefore: historyBefore, historyExchange: historyExchange, includeHistory: conversation.returnsHistory,
                        historyLimit: recent)
            consumeRead(readView, turn: turn, peer: peer, message: refreshed.readInput?["message_id"]?.nonblankString, scope: scope, conversation: conversation,
                            dataRoot: dataRoot)
            return readView
        }
        guard tool == "agent_message" else { return try await perform(tool, args, turn, conversation, mac) }
        return try await sendInConversation(turn: turn, mac: mac, conversation: conversation, workspace: workspace, tool: tool, args: args,
            agent: agent, name: name, peer: peer, dot: dot, label: label, fresh: fresh, expectsValue: expectsValue, fingerprint: fingerprint,
            previous: previous, store: store, scope: scope, surface: surface, dataRoot: dataRoot, reservation: reservation,
            continuingTurn: continuingTurn, waitSeconds: wait, late: late, perform: perform)
    }

}
