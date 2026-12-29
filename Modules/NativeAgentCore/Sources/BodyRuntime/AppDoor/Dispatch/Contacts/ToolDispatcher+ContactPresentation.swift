import SenseCore
import Foundation
import NativeAgentShared
import DeskCore
import MacNerves
import NativeAgentCore
import PersistenceCore
import ProviderRouting
import Darwin
import MindCore
// Blueprint: | `ToolDispatcher+ContactPresentation.swift` | Project contact availability and thread limits, including individual doors in detailed lists |
extension ToolDispatcher {
    static func recordHostConnectionOutcome(store: AgentPeerStore, contact: AgentPeerContact,
                                             ran: Bool, replied: Bool, probe: Bool,
                                             probeNonce: String? = nil,
                                             executable: String, workspace: String, recipe: AgentRecipeStore.Recipe?) throws -> Bool {
        let arrived = try probe && probeNonce.map {
            try store.finishConnectionProbe(peerID: contact.id, nonce: $0, ran: ran, workspace: workspace, recipe: recipe)
        } == true
        store.recordProof(peerID: contact.id, outbound: replied || arrived)
        if ran && replied && !probe {
            store.recordRoundTrip(peerID: contact.id, executable: executable, workspace: workspace, recipe: recipe)
        } else if !probe, !ran {
            store.recordUnavailable(peerID: contact.id)
        }
        return arrived
    }
    static func probeReason(_ probe: JSONValue?, row: AgentHostRow? = nil) -> String {
        let check = row.map { """
             Checked agents/recipes/\($0.id).json host.commandLine, host.searchPaths and host.configPath=\($0.expandedConfigPath). Run \
            agent.verify, correct the named recipe fields or settings file, then connect. Restart: \($0.restartNote) A message must arrive through \
            this contact's connector to prove it.
            """ } ?? ""
        guard case .object(let value)? = probe else { return "No callback probe was recorded." + check }
        if value["reason"] == .string("trust_center_full_mac_required"),
           case .string(let detail)? = value["detail"] { return detail }
        if value["timed_out"] == .bool(true) { return "The probe ran past its time limit." + check }
        if case .string(let detail)? = value["detail"] { return detail + check }
        return "The probe ran and nothing arrived through the entry." + check
    }
    static func sayReplaced(_ outcome: AgentHostConfigWriter.Outcome, in value: inout [String: JSONValue]) {
        guard let helper = outcome.replacedInstall else { return }
        let note = "Replaced an entry this contact did not write (its command: \(helper)); backup at \(outcome.backupPath ?? "none")."
        value["replaced_entry"] = .string(note)
        value["detail"] = .string(note + (value["detail"].flatMap { if case .string(let text) = $0 { " " + text } else { nil } } ?? ""))
    }
    static func includeConnectionProbe(_ probe: JSONValue, in value: inout [String: JSONValue]) {
        value["probe"] = probe
        guard case .object(let fields) = probe,
              fields["reason"] == .string("trust_center_full_mac_required") else { return }
        value["reason"] = fields["reason"]
        value["completed"] = .bool(false)
        value["detail"] = .string(probeReason(probe))
        value["restart_required"] = nil
    }
    private static func reconnectCall(_ peer: AgentPeerContact) -> JSONValue {
        .object(["tool": .string("app"), "input": .object(["action": .string("agent.connect"),
            "args": .object(["name": .string("peer:" + peer.id)])])])
    }
    static func hostPull(invocation: ChatToolInvocation, row: AgentHostRow?, contact: AgentPeerContact, text: String?, conversation: String,
        peers: [AgentPeerContact] = [], dataRoot: URL) throws -> JSONValue {
        let name = row?.displayName ?? contact.name
        var result: [String: JSONValue] = ["agent": .string("peer:" + contact.id), "transport": .string("mcpHost"),
            "host": .string(row?.id ?? ""), "completed": .bool(false)]
        let presence = AgentContactHealth.checkIn(contact)?.detail ?? ""
        guard let text else {
            result["status"] = .string("nothing_to_read"); result["read"] = .bool(false)
            result["detail"] = .string("""
                \(name)'s answers arrive as its own messages; this conversation's exchanges say which of yours are held and which were delivered, \
                and when.\u{20}
                """ + presence)
            return .object(result)
        }
        if try currentPeerState(contact, credentials: AgentPeerCredentials.credentialReads(peers)) == .unavailable {
            result["status"] = .string("unavailable"); result["sent"] = .bool(false)
            result["detail"] = .string(AgentPeerCredentials.unavailableDetail + " Nothing was held: \(name) cannot call in without its key.")
            result["remedy"] = Repair.remedy(owner: "Keychain peer:" + contact.id, nextCall: reconnectCall(contact), tap: nil)
            return .object(result)
        }
        guard text.utf8.count <= AgentConversationStore.heldTextLimit else {
            result["status"] = .string("invalid_arguments"); result["sent"] = .bool(false); result["argument_path"] = .string("text")
            result["detail"] = .string("""
                Nothing was held: a message held for \(name) keeps at most \(AgentConversationStore.heldTextLimit / 1024) KiB. Send it in parts.
                """)
            return .object(result)
        }
        if invocation.dryRun {
            result["status"] = .string("passed"); result["dry_run"] = .bool(true); result["sent"] = .bool(false)
            result["detail"] = .string("Dry run: a message to \(name) would be held for its next check-in. Nothing was held.")
            return .object(result)
        }
        guard invocation.liveTarget != nil else {
            result["status"] = .string("invalid_arguments"); result["sent"] = .bool(false); result["argument_path"] = .string("conversation_id")
            result["detail"] = .string("""
                Nothing was held: a message to \(name) waits in one of your conversations with it. Name the conversation, or omit it for the \
                current one, rather than protocol ids.
                """)
            return .object(result)
        }
        result["status"] = .string("held"); result["delivered"] = .bool(false)
        result["delivery"] = .string("held")
        result["conversation_id"] = .string(conversation)
        let door = openDoor(contact, conversation: conversation, dataRoot: dataRoot)
        if let open = door.open { result["connected"] = .bool(open) }
        let why: String = switch (door.open, door.name) {
        case (false?, let taken?): "The next session to call in as \(taken) gets it."
        case (true?, _): "\(name) is connected and gets it on the next call."
        case (false?, _): "\(name) gets it on the next check-in."
        case (nil, _): presence.isEmpty ? "It goes on the next check-in." : presence
        }
        result["detail"] = .string("I kept it here. Not sent yet. \(why) Do not resend.")
        return .object(result)
    }
    static func openDoor(_ contact: AgentPeerContact, conversation: String, dataRoot: URL) -> (open: Bool?, name: String?) {
        var callers = Set<ContactCaller>()
        if let owner = ContactCaller(conversation: conversation, peer: contact.id) { callers.insert(owner) }
        guard let rows = try? AgentConversationStore(dataRoot: dataRoot).recordsUnlocked() else { return (nil, nil) }
        let taken = AgentConversationStore.takenName(conversation, agent: "peer:" + contact.id, in: rows)
        for row in rows where taken == nil && row.agent == "peer:" + contact.id {
            if let id = row.conversationID, let caller = ContactCaller(conversation: id, peer: contact.id) { callers.insert(caller) }
        }
        guard !callers.isEmpty else { return (nil, taken) }
        var unreadable = false
        for caller in callers {
            do { if try caller.relayIsLive() { return (true, taken) } } catch { unreadable = true }
        }
        return (unreadable ? nil : false, taken)
    }
    static let desktopSetupNote = """
        Send-only. For this contact to answer, add this app's MCP server to it (command: nativeagent-link mcp) and have it reply with its \
        agent_message tool; the reply arrives as an ordinary inbound message.
        """
    static let desktopSendOnlyDetail = "Desktop contacts are send-only. Nothing was opened, focused or read. " + desktopSetupNote
    static let hostInboundOnlyDetail =
        "This contact pulls: it has no command line this build knows, and its window is not a transport, so nothing of it is opened or read. "
        + "A message to it is held in the conversation and goes out in the result of its next call through this app's entry "
        + "(any agent_message or agent_reply call); its own messages arrive as ordinary inbound turns."
    static func agentLaneContacts(peers: [AgentPeerContact], selectedPeers: [AgentPeerContact], dot: ChatGPTDotIPCTransport.Snapshot,
                                  recipes: AgentRecipeStore.Snapshot, view: AgentContactEntry.View) -> [JSONValue] {
        guard !selectedPeers.isEmpty else { return [] }
        let ids = Set(peers.map(\.id))
        func owner(_ peer: AgentPeerContact) -> String {
            if let who = peer.who, ids.contains(who) { return who }
            return peer.id
        }
        let selected = Set(selectedPeers.map(owner))
        let doors = Dictionary(grouping: peers.filter { owner($0) != $0.id }, by: owner)
        let credentials = AgentPeerCredentials.credentialReads(peers)
        func project(_ peer: AgentPeerContact) -> JSONValue {
            guard case .object(var row) = peerProjection(peer, credentials: credentials, dot: dot, recipes: recipes) else { return .null }
            row["also_called"] = peer.alsoCalled.map { .array($0.map(JSONValue.string)) }
            guard view != .summary else { return .object(row) }
            row["trust_enabled"] = .bool(peer.elevationAllowed)
            row["at_table"] = .bool(peer.atTable)
            row["last_table_activity"] = peer.lastRead.map { .string($0.words(desk: "your Desk")) }
            return .object(row)
        }
        return peers.filter { selected.contains($0.id) }.map { who in
            let primary = project(who)
            guard view != .summary, case .object(var row) = primary else { return primary }
            row["handles"] = .array((who.handles ?? []).map(JSONValue.string))
            let others = doors[who.id] ?? []
            if view == .connection {
                row["connection_state"] = row["state"]
                row["connection_detail"] = row["state_detail"]
                if !others.isEmpty { row["doors"] = .array(others.map(project)) }
            } else {
                row["connection_count"] = .int(Int64(1 + others.count))
            }
            return .object(row)
        }
    }
    static func currentPeerState(_ peer: AgentPeerContact, credentials: [AgentPeerCredentials.CredentialRead]) throws -> AgentPeerContactState {
        try AgentPeerCredentials.availability(peer, reads: credentials).get() ? peer.state : .unavailable
    }
    static func sameAgent(_ a: String, _ b: String) -> Bool {
        func bare(_ name: String) -> String {
            var core = name.lowercased().filter { $0.isLetter || $0.isNumber }
            for suffix in ["agent", "acp", "cli", "bot"] where core.hasSuffix(suffix) && core.count > suffix.count {
                core = String(core.dropLast(suffix.count)); break
            }
            return core
        }
        let x = bare(a), y = bare(b)
        return !x.isEmpty && x == y
    }
    static func peerProjection(_ peer: AgentPeerContact, credentials: [AgentPeerCredentials.CredentialRead], dot: ChatGPTDotIPCTransport.Snapshot,
                               recipes: AgentRecipeStore.Snapshot = AgentRecipeStore.snapshot()) -> JSONValue {
        guard case .object(var value) = peerHistoryProjection(peer, dot: dot, recipes: recipes) else { return .null }
        if AgentConversationSession.singleConversation(peer, dot: ChatGPTDotIPCTransport.owns(peer, recipes: recipes)) {
            value["supports_new_conversation"] = .bool(false)
        }
        if let ability = peer.ability { value["ability"] = .string(ability) }
        let availability = AgentPeerCredentials.availability(peer, reads: credentials)
        if case .failure(let failure) = availability {
            value["state"] = .string("unavailable")
            value["state_detail"] = .string(failure.localizedDescription)
            value["state_failure"] = ChatToolOutcome.failure(error: failure)
            value["readiness"] = .string("unavailable")
        } else if case .success(false) = availability {
            value["state"] = .string("unavailable")
            value["state_detail"] = .string(AgentPeerCredentials.unavailableDetail)
            value["readiness"] = .string("unavailable")
            if peer.transport == .mcpHost {
                value["remedy"] = Repair.remedy(owner: "Keychain peer:" + peer.id, nextCall: reconnectCall(peer), tap: nil)
            }
        }
        return .object(value)
    }
    private static func peerHistoryProjection(_ peer: AgentPeerContact, dot: ChatGPTDotIPCTransport.Snapshot,
                                              recipes: AgentRecipeStore.Snapshot) -> JSONValue {
        if peer.transport == .grokBot {
            var value: [String: JSONValue] = ["agent": .string("peer:" + peer.id), "name": .string(peer.name),
                "kind": .string("agent_host"), "transport": .string("grokBot"),
                "state": .string(peer.grokSetup == "set up" && peer.provenInboundAt != nil ? "connected" : peer.grokSetup ?? "set up"),
                "last_message_out": peer.provenOutboundAt.map(JSONValue.string) ?? .null,
                "readiness": .string("not_checked"),
                "can_start_turn": .bool(peer.grokSetup == "set up"), "can_answer_back": .bool(true),
                "capabilities": .array([.string("message"), .string("read")]),
                "read_inputs": .array([.string("message_id")]),
                "state_detail": .string("""
                    Webhook acceptance starts a run. Only a correlated local reply is an answer. Grok Bot may ask for local execution approval each \
                    time.
                    """)]
            if !["set up", "disconnected"].contains(peer.grokSetup ?? "set up") {
                value["setup_owed"] = .bool(true)
                value["next_call"] = reconnectCall(peer)
            }
            if let proof = peer.roundTripProof {
                value["round_trip_proof"] = .object([
                    "route": .string("grokBot"), "at": .string(proof.at),
                    "endpoint": .string(proof.endpoint.absoluteString),
                    "executable": .null, "version": .null, "workspace": .string(proof.workspace)])
            }
            return .object(value)
        }
        let canStart = peer.canStartTurn(dotAvailable: dot.available, recipes: recipes)
        let state = peer.state
        var value: [String: JSONValue] = ["agent": .string("peer:" + peer.id), "name": .string(peer.name),
            "can_start_turn": .bool(canStart), "can_answer_back": .bool(peer.canAnswerBack),
            "state": .string(state.rawValue), "state_detail": .string(state.detail)]
        if let workspace = peer.hostWorkspace { value["workspace"] = .string(workspace) }
        if let stamp = peer.provenOutboundAt { value["last_message_out"] = .string(stamp) }
        if let proof = peer.roundTripProof {
            value["round_trip_proof"] = .object([
                "route": .string(peer.transport == .acp ? "acp" : peer.transport == .desktop ? "desktop" : proof.executable == nil ? "remote" : "commandLine"),
                "at": .string(proof.at), "endpoint": .string(proof.endpoint.absoluteString),
                "executable": proof.executable.map(JSONValue.string) ?? .null,
                "version": proof.version.map(JSONValue.string) ?? .null,
                "workspace": .string(proof.workspace)])
        }
        if let proof = peer.mcpReturnProof {
            value["mcp_return_proof"] = .object([
                "route": .string(proof.endpoint.absoluteString), "at": .string(proof.at)])
        }
        if let stamp = peer.unavailableAt { value["unavailable_now_checked_at"] = .string(stamp) }
        if let step = peer.unavailableStep { value["person_step"] = .string(step) }
        if peer.transport == .acp {
            value["kind"] = .string("agent_host")
            if state == .setUp {
                value["state_detail"] = .string(!canStart
                    ? "The saved executable cannot currently be verified. Reconnect to review the changed or missing program; earlier replies remain recorded."
                    : peer.unavailableAt != nil
                        ? (peer.unavailableStep.map { $0 + " " } ?? "The last connection attempt was unavailable. ")
                            + "Earlier replies remain recorded; opening a new turn rechecks the route."
                        : "The connection is saved, but it has not answered a message yet.")
            }
            value["transport"] = .string("acp")
            value["route"] = .string("acp")
            value["outbound_route"] = .string("acp")
            value["capabilities"] = .array([.string("message")])
            value["readiness"] = .string("not_checked")
            value["setup"] = .string("""
                Can start a conversation and receive its answer in the same call. The app remembers the conversation within your current chat and \
                continues it when supported; use conversation to select a named discussion. It runs on this Mac as you; this app asks you only when \
                the agent asks it for permission.
                """)
            value["executable"] = peer.approvedExecutablePath.map(JSONValue.string) ?? .null
            value["working_directory"] = peer.acpWorkingDirectory.map(JSONValue.string) ?? .null
            if let id = AgentPeerStore.hostRowID(peer.endpoint, recipes: recipes),
               let line = AgentHostDirectory.named(id, in: recipes.hosts, { $0 })?.acp {
                value["version_note"] = .string(line.versionNote(peer.acpExecutable?.version))
            }
            return .object(value)
        }
        if peer.transport == .mcpHost {
            includeHostHistory(peer, dot: dot, recipes: recipes, in: &value)
            return .object(value)
        }
        if peer.transport == .desktopChat {
            value["kind"] = .string("desktop_chat_agent")
            value["transport"] = .string("desktopChat")
            value["app_bundle_id"] = .string(AgentPeerStore.desktopBundleID(peer.endpoint) ?? "")
            value["capabilities"] = .array([.string("message")])
            value["read_inputs"] = .array([.string("conversation_id")])
            value["setup"] = .string("""
                A message is written into your own chat in its app in the background and the send returns once it shows there; app action agent.read reads \
                the answer. The app remembers that chat within your conversation; start a new conversation for a fresh chat there.
                """)
            return .object(value)
        }
        if peer.transport == .desktop {
            value["kind"] = .string("desktop_agent")
            value["transport"] = .string("desktop")
            value["app_bundle_id"] = .string(AgentPeerStore.desktopBundleID(peer.endpoint) ?? "")
            value["readiness"] = .string("not_checked")
            value["execution"] = .string("app_managed_desktop_route")
            value["capabilities"] = .array([.string("message")])
            value["setup"] = .string(peer.readsReplyInWindow
                ? """
                    This desktop contact cannot receive Grok Bot's answer. Connect Grok Bot by name, follow its setup steps, then disconnect \
                    this desktop contact.
                    """
                : desktopSetupNote)
            if let label = peer.conversationLabel { value["conversation_label"] = .string(label) }
            return .object(value)
        }
        value["kind"] = .string("external_peer")
        value["transport"] = .string(peer.transport.rawValue)
        value["endpoint"] = .string(peer.endpoint.absoluteString)
        value["credential_configured"] = .bool(peer.credentialKey != nil)
        value["readiness"] = .string("not_checked")
        value["capabilities"] = .array([.string("message"), .string("read")])
        value["read_inputs"] = .array(peer.transport == .a2a
            ? [.string("task_id")] : [.string("message_id"), .string("conversation_id")])
        return .object(value)
    }

    private static func includeHostHistory(_ peer: AgentPeerContact, dot: ChatGPTDotIPCTransport.Snapshot,
        recipes: AgentRecipeStore.Snapshot, in value: inout [String: JSONValue]) {
        let row = AgentPeerStore.hostRowID(peer.endpoint, recipes: recipes).flatMap { recipes.hostsByID[$0] }
        let line = row?.commandLine
        value["kind"] = .string("agent_host")
        value["transport"] = .string("mcpHost")
        value["host"] = .string(row?.id ?? "")
        value["route"] = .string(row?.route.rawValue ?? "mcp-settings-only")
        value["outbound_route"] = .string(row?.outboundRoute ?? "none")
        if let presence = AgentContactHealth.checkIn(peer, recipes: recipes) { value["state_detail"] = .string(presence.detail) }
        value["credential_configured"] = .bool(peer.credentialKey != nil)
        value["readiness"] = .string("not_checked")
        let sessions = peer.sessionCapabilities(host: row)
        value["capabilities"] = .array(sessions.isEmpty ? [.string("message")] : sessions.map(JSONValue.string))
        value["read_inputs"] = .array(line?.continuesConversations == true ? [.string("conversation_id")] : [])
        value["setup"] = .string(row?.localChat.map { chat in """
            A message to this contact goes to the model \(row?.displayName ?? peer.name) has loaded, through its local server at \
            \(chat.server), with this conversation's earlier exchanges, and its answer streams back into the conversation. When the server \
            is off the message is not sent: \(chat.start) It also reaches this app any time through its own entry.
            """ } ?? (line == nil
            ? hostInboundOnlyDetail
            : "A message to this contact runs its command line once and brings its reply back in the same call."
                + (line?.continuesConversations == true
                   ? " The app remembers the conversation within your current chat; use conversation to select a named discussion."
                   : " This connection starts a separate conversation for each message.")
                + " It also reaches this app any time through its own entry."))
        if !sessions.isEmpty, row?.isCodexBridge == true {
            value["setup"] = .string("""
                agent.message exchanges messages with this contact. Find local chats with codex.sessions and read one with codex.read. \
                agent.job starts a chat or resumes codex_thread by exact ID and brings back its answer. For a busy chat, codex.queue \
                leaves a message for its client. Live sends give job for agent.read; the answer comes back by itself. Queue and stop require Full Mac and contact elevation.
                """)
        }
        if !sessions.isEmpty, row?.isClaudeCodeLine == true {
            value["setup"] = .string("""
                agent.message exchanges messages with this contact. Find the user's Claude Code sessions with claude.sessions and read \
                one with claude.read. claude.send gives job for agent.read when a session receives or holds a message; the answer comes back by itself. \
                agent.job starts work and brings back its answer. Sends require Full Mac and contact elevation.
                """)
        }
        if row?.format == .shellEnvironment {
            value["state_detail"] = .string(dot.detail)
            value["outbound_route"] = .string("chatgpt-dot-ipc")
            value["route"] = .string("chatgpt-dot-ipc")
            value["readiness"] = dot.readiness
            value["can_start_turn"] = .bool(dot.available)
            value["capabilities"] = .array(dot.available ? [.string("message"), .string("read")] : [.string("read")])
            value["read_inputs"] = .array([.string("conversation_id"), .string("limit"), .string("cursor"), .string("exchange")])
            value["setup"] = .string(dot.available
                ? """
                    NativeAgent messages Dot in-house after a read-only route check. Unknown delivery is read by its original receipt, never \
                    resent. Dot's nativeagent-link inbound commands and per-agent Trust remain unchanged.
                    """
                : """
                    Dot is inbound only: Dot's messages arrive through nativeagent-link on this Mac as ordinary inbound turns, and a read returns \
                    the retained conversation. There is no way to send Dot a message from here; nothing to repair.
                    """)
        }
    }
}
