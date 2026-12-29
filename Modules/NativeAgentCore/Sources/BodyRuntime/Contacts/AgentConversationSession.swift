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
        if tool == "agent_read", input["cursor"]?.nonblankString != nil, input["job"]?.nonblankString != nil,
           input["wait_seconds"]?.integerValue != nil || input["await_jobs"]?.arrayValue != nil {
            throw ToolFailureError("Use the job's background read_with outside a wait.", effects: .none)
        }
        if tool == "agent_read", input["destination"] != nil,
           input["job"]?.nonblankString == nil || input["await_jobs"] != nil || input["wait_seconds"] != nil {
            throw ToolFailureError("I can check a destination with one job outside a wait.", effects: .none)
        }
        if tool == "agent_read", (input["await_jobs"] ?? .null) != .null || input["job"]?.nonblankString != nil && (input["wait_seconds"] ?? .null) != .null {
            return try await AgentJobs.awaitEnd(input: input, turn: turn, session: scope,
                audience: .init(workspace, scope: scope, root: dataRoot), dataRoot: dataRoot)
        }
        if tool == "agent_read" || tool == "agent_cancel", let id = input["job"]?.stringValue {
            if tool == "agent_read" { try AgentReadArgs.validateListing(input, peer: nil) }
            return try await AgentJobs.answer(tool: tool, id: id, agent: input["agent"]?.stringValue, attempt: input["attempt"]?.nonblankString,
                cursor: input["cursor"]?.nonblankString, destination: Projects.Destination.read(input["destination"]), surface: surface,
                turn: turn, audience: .init(workspace, scope: scope, root: dataRoot), dataRoot: dataRoot)
        }
        var input = input
        let inferred: InferredConversation?
        if tool == "agent_read" || tool == "agent_cancel", input["agent"]?.stringValue == nil, let exchange = input["exchange"]?.nonblankString,
           let contact = try HeldSends(dataRoot: dataRoot).read(exchange).sent?.contact ?? (tool == "agent_cancel"
               ? AgentConversationStore(dataRoot: dataRoot).records().first { $0.card(awaiting: exchange) != nil }?.agent : nil) {
            input["agent"] = .string(contact)
            inferred = nil
        } else if tool == "agent_read" || tool == "agent_cancel", input["agent"]?.stringValue == nil {
            let store = AgentConversationStore(dataRoot: dataRoot)
            let exchange = input["exchange"]?.nonblankString
            let conversationID = input["conversation_id"]?.nonblankString
            guard tool == "agent_read", exchange != nil || conversationID != nil else {
                throw ToolFailureError("Name the agent whose conversation this is, or job for a job's id.", argumentPath: "agent", effects: .none)
            }
            let rows = try store.records(reconcilingApprovals: exchange == nil)
            let contact = try exchange.flatMap { try Self.contact(forExchange: $0, in: rows) }
            let selection = conversationID.map { store.selectConversationID($0, scope: scope, agent: contact, in: rows) }
            guard let agent = contact ?? selection?.agent else {
                throw ToolFailureError("I couldn’t identify the contact from the saved conversations. Supply agent.", argumentPath: "agent", effects: .none)
            }
            input["agent"] = .string(agent)
            inferred = (rows, selection?.record ?? .success(nil))
        } else { inferred = nil }
        if tool == "agent_message" {
            try AgentMessageFiles.admit(conversation: conversation, input: &input, dataRoot: dataRoot)
        }
        let given = tool == "agent_message" ? input.removeValue(forKey: "wait_seconds") ?? .null : .int(0)
        let wait = AskedWait(given, least: 0, longest: 120)
        guard wait != nil || given == .null else {
            throw ToolFailureError("wait_seconds must be an integer from 0 to 120; omit it for this contact's default.",
                argumentPath: "wait_seconds", effects: .none)
        }
        let result: JSONValue
        do {
            let answer = try await dispatchConversation(turn: turn, mac: mac, conversation: conversation, workspace: workspace, tool: tool, input: input,
                surface: surface, scope: scope,
                dataRoot: dataRoot, reservation: reservation, waitSeconds: wait?.seconds, inferred: inferred, perform: perform)
            result = wait?.telling(answer) ?? answer
        } catch let stale as AgentConversationStore.StaleSend {
            return staleSendReceipt(stale, turn: turn, dataRoot: dataRoot)
        }
        if tool == "agent_read", input["exchange"]?.nonblankString != nil { return result }
        if tool == "agent_read", !readRefused(result), case .object(var fields) = result,
           fields["status"] != .string("unavailable"), fields["state"] != .string("unknown_contact"),
           !["failed", "error", "refused", "not_found"].contains(fields["status"]?.nonblankString ?? "") || fields["thread_id"] != nil {
            fields["execution"] = .string("executed")
            fields["effect"] = .string("none")
            try await graphEntity(of: fields["agent_id"]?.nonblankString ?? input["agent"]?.nonblankString, dataRoot: dataRoot, into: &fields)
            return .object(fields)
        }
        return result
    }

    static func contact(forExchange id: String, in rows: [AgentConversationRecord]) throws -> String? {
        let contacts = Set(rows.lazy.filter { $0.containsExchange(id) }.map(\.agent))
        guard contacts.count <= 1 else {
            throw ToolFailureError("This exchange matches several contacts. Supply agent to choose one.", argumentPath: "agent", effects: .none)
        }
        return contacts.first
    }

    static func singleConversation(_ peer: AgentPeerContact, dot: Bool) -> Bool {
        peer.transport == .desktop || peer.transport == .grokBot || (dot && peer.ability == nil)
    }

    private static func separateThreadRefused(_ name: String, label: String?) -> JSONValue {
        let code = AgentCommunicationError.Code.oneConversation.rawValue
        return .object(["agent": .string(name), "conversation": .string(label ?? "Main"),
            "status": .string("refused"), "reason": .string(code), "failure_code": .string(code), "state": .string("attention"),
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
        let cursor: String?
        let since: Date?
        let fresh: Bool
        let expectsValue: JSONValue?
    }

    private static func conversationArguments(tool: String, input: [String: JSONValue]) throws -> ConversationArguments {
        var args = input.filter { $0.value != .null }
        let label = args.removeValue(forKey: "conversation")?.nonblankString
        let clearQueue = args.removeValue(forKey: "clear_queue") == .bool(true)
        let cursor = agentIsBot(args) ? nil : args.removeValue(forKey: "cursor")?.nonblankString
        let since = agentIsBot(args) ? nil : try args.removeValue(forKey: "since")?.nonblankString.map(TraceFilters.start)
        if cursor != nil, tool != "agent_read" || args["details"] == .bool(true) {
            throw AgentConversationStore.Failure(message: "A cursor reads on in a conversation with agent.read, without details.")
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
        return ConversationArguments(args: args, label: label, clearQueue: clearQueue, cursor: cursor, since: since, fresh: fresh, expectsValue: expectsValue)
    }

    private static func dispatchKnownConversation(turn: Turn, mac: MacOperationContext, conversation: AgentConversationContext,
        workspace: WorkspaceOperation, tool: String, options: ConversationArguments, agent: String, peer: AgentPeerContact?, botName: String?,
        dot: Bool, surface: String, scope: String, dataRoot: URL, reservation: String?, waitSeconds: Int?,
        inferred: InferredConversation?, perform: @escaping Dispatch) async throws -> JSONValue {
        var args = options.args
        if tool == "agent_read", peer?.transport != .a2a, let asked = args[AgentReadArgs.historyLengthField.name],
           case .int(let count) = asked, count >= 1 {
            args[AgentReadArgs.historyLengthField.name] = nil
            if args[AgentReadArgs.limitField.name] ?? .null == .null { args[AgentReadArgs.limitField.name] = .int(Int64(turn.reach.rows(Int(exactly: count), usual: 100, most: 100))) }
        }
        if tool == "agent_read" { try AgentReadArgs.validateListing(args, peer: peer) }
        var label = options.label
        let (clearQueue, cursor, fresh, expectsValue) = (options.clearQueue, options.cursor, options.fresh, options.expectsValue)
        let continuingTurn: Turn? = tool == "agent_message" && reservation == nil && turn.userInitiatedSend?.matches(args) != true
            ? turn : nil
        let store = AgentConversationStore(dataRoot: dataRoot)
        if tool == "agent_read", let exchange = args["exchange"]?.nonblankString {
            return try readExchange(exchange, agent: agent, name: peer?.name ?? botName ?? agent, label: label,
                                    args: args, inferred: inferred, store: store, turn: turn, dataRoot: dataRoot)
        }
        if tool == "agent_read", !conversation.isInternalRead, label == nil, cursor == nil, options.since == nil,
           let read = retainedProtocolRead(peer: peer, agent: agent, args: args, store: store, turn: turn, dataRoot: dataRoot) {
            return read
        }
        let records = Result { try inferred?.rows ?? store.records(reconcilingApprovals: continuingTurn == nil) }
        if tool == "agent_cancel", let exchange = args["exchange"]?.nonblankString {
            return try await withdraw(exchange, agent: agent, name: peer?.name ?? botName ?? agent, peer: peer, label: label, scope: scope,
                rows: records.get(), store: store, turn: turn)
        }
        let late = try tool == "agent_message" && waitSeconds == nil && reservation == nil && expectsValue != .bool(false)
            && turn.userInitiatedSend?.matches(args) != true && lateToAnswer(peer, rows: records.get(), dataRoot: dataRoot)
        let wait = late ? admissionWaitSeconds : waitSeconds ?? defaultWaitSeconds
        let selection = try selectConversation(tool, options: options, args: &args, records: records, store: store,
                                               agent: agent, peer: peer, scope: scope, turn: turn, dot: dot,
                                               reservation: reservation, inferred: inferred)
        let pinned = selection.record, count = selection.count
        label = selection.label
        let advanced: Set<String> = ["conversation_id", "message_id", "task_id", "limit", "offset"]
        let listing = tool == "agent_read" && AgentReadArgs.hasListingFilters(args)
        if !dot, reservation == nil, listing || args.contains(where: {
            (advanced.contains($0.key) || (tool != "agent_read" && AgentReadArgs.listingFields[$0.key] != nil)) && $0.value != .string("")
                && !(tool == "agent_read" && label != nil && ["limit", "offset"].contains($0.key))
        }) {
            if tool == "agent_read", label != nil, let row = try pinned ?? store.find(scopeSessionID: scope, agent: agent, label: label, in: records.get()),
               [nil, row.conversationID].contains(args["conversation_id"]?.nonblankString) {
                args["conversation_id"] = row.conversationID.map(JSONValue.string); label = nil
            }
            guard label == nil, !fresh, cursor == nil, options.since == nil else { throw AgentConversationStore.Failure(
                message: "Choose either a conversation, by name, cursor or since, or exact protocol identifiers, not both.") }
            if tool == "agent_message" {
                var exactArgs = args
                exactArgs["expects_reply"] = expectsValue
                return try await sendExact(turn: turn, mac: mac, conversation: conversation, workspace: workspace, agent: agent, peer: peer,
                    args: exactArgs, surface: surface, scope: scope, continuingTurn: continuingTurn,
                                           dataRoot: dataRoot, waitSeconds: wait, late: late, perform: perform)
            }
            let exact = try await perform(tool, args, turn, conversation, mac)
            if tool == "agent_read" {
                consumeRead(exact, peer: peer, message: args["message_id"]?.nonblankString, scope: scope, conversation: conversation, dataRoot: dataRoot)
                return readRefused(exact) ? exact : AgentConversationView.read(exact, agent: agent, input: args)
            }
            return exact
        }
        let name = peer?.name ?? botName ?? agent.capitalized
        let fingerprint = peer.map(AgentConversationStore.routeFingerprint)
        if tool == "agent_read", fresh { throw AgentConversationStore.Failure(message: "Start a new conversation by sending its first message.") }
        var story = ContactStory(agent: agent, name: name, dataRoot: dataRoot, turn: turn, cursor: cursor, since: options.since, limit: count)
        if tool == "agent_read", agent.hasPrefix("peer:"), label != nil, !dot, peer.map({ singleConversation($0, dot: dot) }) != true {
            let rows = try records.get()
            guard let row = try pinned ?? store.find(scopeSessionID: scope, agent: agent, label: label, in: rows) else {
                let names = Set(rows.filter { $0.agent == agent }.map(\.label)).sorted()
                return .object(["status": .string("no_history"), "state": .string("no_history"), "agent": .string(name), "agent_id": .string(agent),
                    "exchanges": .array([]), "clipped": .bool(false), "conversations": .array(names.prefix(40).map(JSONValue.string)),
                    "detail": .string("No conversation with \(name) is called “\(label ?? "")”. Leave conversation out to read everything between us.")])
            }
            story.conversation = row
        }
        let opened: SessionStory.Fields = ["status": .string("read"), "agent": .string(name), "agent_id": .string(agent)]
        if tool == "agent_read", dot, args["message_id"]?.nonblankString != nil || cursor == nil {
            if let sent = args["message_id"]?.nonblankString {
                return Self.exchange(sent, agent: agent, name: name, row: nil, turn: turn, dataRoot: dataRoot)
            }
            let pulled = try await perform(tool, args, turn, conversation, mac)
            guard !readRefused(pulled), let facts = pulled.objectValue, facts["status"] != .string("unavailable") else { return pulled }
            return story.told(facts.merging(opened) { fact, _ in fact })
        }
        if tool == "agent_read", cursor != nil {
            if peer?.transport == .grokBot { story.besides = try await routineTurns(agent, workspace: workspace, dataRoot: dataRoot) }
            return story.told(opened)
        }
        if fresh, agent.hasPrefix("bot:") || peer.map({ singleConversation($0, dot: dot) }) == true {
            return separateThreadRefused(name, label: label)
        }
        if agent.hasPrefix("bot:"), let label, label != "Main" {
            return separateThreadRefused(name, label: label)
        }
        var previous = try pinned ?? store.find(scopeSessionID: scope, agent: agent, label: label, in: records.get())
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
            return try await readConversation(previous, story: story, opened: opened, peer: peer, args: args,
                turn: turn, mac: mac, conversation: conversation, workspace: workspace, store: store, scope: scope,
                dataRoot: dataRoot, perform: perform)
        }
        guard tool == "agent_message" else { return try await perform(tool, args, turn, conversation, mac) }
        return try await sendInConversation(turn: turn, mac: mac, conversation: conversation, workspace: workspace, tool: tool, args: args,
            agent: agent, name: name, peer: peer, dot: dot, label: label, fresh: fresh, expectsValue: expectsValue, fingerprint: fingerprint,
            previous: previous, store: store, scope: scope, surface: surface, dataRoot: dataRoot, reservation: reservation,
            continuingTurn: continuingTurn, waitSeconds: wait, late: late, perform: perform)
    }

    private static func readExchange(_ full: String, agent: String, name: String, label: String?, args: [String: JSONValue],
                                     inferred: InferredConversation?, store: AgentConversationStore, turn: Turn, dataRoot: URL) throws -> JSONValue {
        let read: JSONValue
        let selectors = args.filter { ["conversation_id", "message_id", "task_id"].contains($0.key) && $0.value != .null && $0.value != .string("") }
        do {
            let known = try (inferred?.rows ?? store.records(reconcilingApprovals: false)).filter { $0.agent == agent }
            let rows = AgentConversationStore.matching(label, in: known)
            let held = store.held.read(full)
            let tracked = held.sent.flatMap { $0.contact == agent ? $0 : nil }
            let row = rows.first { row in
                if let owner = tracked?.row { return row.id == owner }
                return row.containsExchange(full)
            }
            guard label == nil || row != nil, selectors.allSatisfy({ row?.holds(full, $0.key, $0.value) == true }) else {
                throw AgentCommunicationError.invalid(.conversationMismatch,
                    "the conversation you named does not hold exchange \(full). Read it by agent and exchange alone")
            }
            read = Self.exchange(full, agent: agent, name: name, row: row, turn: turn, dataRoot: dataRoot)
        } catch {
            if label != nil || !selectors.isEmpty { throw error }
            read = Self.exchange(full, agent: agent, name: name, row: nil, turn: turn, dataRoot: dataRoot,
                detail: error.localizedDescription)
        }
        if case .string(let send)? = JSONValue.objectArray(read.objectValue?["exchanges"]).first?["held_answer"] { turn[HeldSends.Carries.self]?.take(send, turn: turn, dataRoot: dataRoot) }
        return read
    }

    private static func selectConversation(_ tool: String, options: ConversationArguments, args: inout [String: JSONValue],
                                           records: Result<[AgentConversationRecord], Error>, store: AgentConversationStore,
                                           agent: String, peer: AgentPeerContact?, scope: String, turn: Turn, dot: Bool,
                                           reservation: String?, inferred: InferredConversation?) throws
        -> (record: AgentConversationRecord?, label: String?, count: Int) {
        var label = options.label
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
        var count = turn.reach.rows(nil, usual: 100, most: 100)
        if agent.hasPrefix("peer:"), args["message_id"]?.nonblankString == nil, args["task_id"]?.nonblankString == nil {
            count = try SessionStory.limit(args, SessionStory.room(turn))
            args.removeValue(forKey: "limit")
            args.removeValue(forKey: "offset")
        }
        if !dot, tool == "agent_message" || tool == "agent_read", label == nil, !options.fresh, let conversation = args["conversation_id"]?.nonblankString,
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
        return (pinned.record, label, count)
    }

    private static func readConversation(_ previous: AgentConversationRecord?, story: ContactStory, opened: SessionStory.Fields,
                                         peer: AgentPeerContact?, args: [String: JSONValue], turn: Turn, mac: MacOperationContext,
                                         conversation: AgentConversationContext, workspace: WorkspaceOperation, store: AgentConversationStore,
                                         scope: String, dataRoot: URL, perform: Dispatch) async throws -> JSONValue {
        var story = story
        if story.agent.hasPrefix("bot:") {
            return AgentConversationView.withQueue(try await perform("agent_read", args, turn, conversation, mac), row: previous)
        }
        if peer?.transport == .grokBot { story.besides = try await routineTurns(story.agent, workspace: workspace, dataRoot: dataRoot) }
        guard let row = previous else {
            var none = opened
            none["state"] = .string("ready")
            let told = story.told(none)
            guard var fields = told.objectValue, fields["status"] == .string("read"), fields["exchanges"]?.arrayValue?.isEmpty == true else { return told }
            fields["status"] = .string("no_history"); fields["state"] = .string("no_history")
            fields["detail"] = .string("No conversation history with this contact. Send your first message to start one.")
            return .object(fields)
        }
        let refreshed = try await refresh(turn: turn, mac: mac, conversation: conversation, row, store: store, input: args, perform: perform)
        let details = args["details"] == .bool(true)
        let told = details ? AgentConversationView.detailed(refreshed, dataRoot: dataRoot)
            : story.told(AgentConversationView.storyHead(refreshed, peer: peer, dataRoot: dataRoot))
        if details || ContactStory.shows(refreshed.operationID, whole: told) {
            consumeRead(refreshed.receipt, peer: peer, message: refreshed.readInput?["message_id"]?.nonblankString, scope: scope,
                conversation: conversation, dataRoot: dataRoot)
        }
        return told
    }
}
