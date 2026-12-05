import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `SwiftToolDispatcher+HostRoutes.swift` | Grok, host-contact and desktop routes |

extension SwiftToolDispatcher {
    func grokRoute(turn: Turn, invocation: ChatToolInvocation, session: String?, args: PeerConversationArgs,
                           peer: AgentPeerContact, sending: Bool) throws -> JSONValue {
        guard args.taskID == nil else { throw AgentCommunicationError.invalid("Grok uses message_id") }
        if !sending {
            let id = try Self.peerString(args.messageID, "message_id", max: 36)!
            return GrokBotRoute.projection(try GrokRequestStore(dataRoot: dataRoot).read(id, peer: peer.id))
        }
        let session = turn.verifiedSessionID ?? session ?? ""
        guard !session.isEmpty else { throw AgentCommunicationError.invalid("Send from a chat so Grok's reply can return there") }
        let grokConversation = GrokBotRoute.conversation(peer: peer.id)
        if let requested = try Self.peerString(args.conversationID, "conversation_id", max: 128, required: false), requested != grokConversation {
            throw AgentCommunicationError.invalid("Grok has one conversation, \(grokConversation); its replies return to the chat asking")
        }
        let id = try Self.peerString(args.messageID, "message_id", max: 36, required: false)
            ?? invocation.liveTarget?.operationID ?? UUID().uuidString.lowercased()
        let text = try Self.peerString(args.message?.text, "text", max: 64000)!
        // App checks running status; no secrets travel in this internal plan.
        return .object(["status": .string("grok_send"), "peer_id": .string(peer.id),
            "message_id": .string(id), "asking_session": .string(session), "text": .string(text)])
    }
    static func hostPullConversation(peer: AgentPeerContact, requested: String?) -> String? {
        guard peer.transport == .mcpHost, peer.ability == nil, !ChatGPTDotIPCTransport.owns(peer) else { return nil }
        let held = ContactCaller.held(requested, peer: peer.id)
        let shared = AgentConversationStore.heldThread(peerID: peer.id)
        let host = hostContactRow(peer)
        if host?.localChat != nil, held == nil || held == shared { return nil }
        if held == nil, host?.acp != nil || host?.commandLine != nil { return nil }
        return held ?? shared
    }

    private static func hostContactRow(_ peer: AgentPeerContact) -> AgentHostRow? {
        AgentPeerStore.hostRowID(peer.endpoint).flatMap { id in AgentHostDirectory.rows.first { $0.id == id } }
    }

    func hostContactRoute(turn: Turn, invocation: ChatToolInvocation, args: PeerConversationArgs, peer: AgentPeerContact, agent: String,
                              sending: Bool, store: AgentPeerStore, surface: String) async throws -> JSONValue {
        if ChatGPTDotIPCTransport.owns(peer) { return try await chatGPTDotMessage(turn: turn, args, peer: peer, sending: sending) }
        let row = Self.hostContactRow(peer)
        // A conversation lives on the door it was opened through. Command hosts run their declared CLI; pull-only hosts, and the threads the
        // contact opened by calling in (its own, or one caller's), retain the message until its next inbound call.
        let heldThread = ContactCaller.held(args.conversationID, peer: peer.id)
        // A host with a local chat server answers there, live. Only a conversation one of its callers opened by calling in stays with that caller;
        // the contact's own conversation (the thread no caller owns) goes live like a new one.
        if let row, row.localChat != nil, heldThread == nil || heldThread == ContactCaller.shared(peer: peer.id) {
            guard sending else {
                return .object(["status": .string("nothing_to_read"), "completed": .bool(false),
                    "detail": .string("The answer returns with the message; there is no saved answer to recover here.")])
            }
            guard args.messageID == nil, args.taskID == nil else {
                throw AgentCommunicationError.invalid("This contact takes text and conversation_id only.")
            }
            return try await hostLocalChatRun(invocation: invocation, row: row, contact: peer, message: Self.peerString(args.message?.text, "text", max: 64000)!,
                                              conversationID: Self.peerString(args.conversationID, "conversation_id", max: 1024, required: false),
                                              store: store, surface: surface)
        }
        // A host whose recipe opens live conversations (ACP) is reached that way, never left to its next check-in: its contact moves to
        // that route by one reconnect.
        if let row, row.acp != nil, heldThread == nil, sending {
            return .object(["status": .string("reconnect_required"), "agent": .string(agent), "sent": .bool(false), "completed": .bool(false),
                "detail": .string("""
                    \(row.displayName) opens live two-way conversations over ACP, and this contact is still on its old check-in route. \
                    Reconnect it once, then send again. Nothing was sent.
                    """),
                "remedy": Repair.remedy(owner: peer.name, nextCall: try? JSONValue.parse(Data(ToolFailureError.call("app", [
                    "action": .string("agent.connect"), "args": .object(["name": .string("peer:" + peer.id)])]).utf8)),
                    tap: nil, instruction: "Reconnect this contact with next_call, then send the message again.")])
        }
        guard let row, row.commandLine != nil, heldThread == nil else {
            let snapshot = try Self.checkedPeerSnapshot(peer.id, store: store)
            return try Self.hostPull(invocation: invocation, row: row, contact: snapshot.contact, text: sending ? Self.peerString(args.message?.text, "text", max: 64000)
                : nil, conversation: heldThread ?? AgentConversationStore.heldThread(peerID: peer.id),
                                     peers: snapshot.peers, dataRoot: dataRoot)
        }
        guard sending else {
            let (current, peers) = try Self.checkedPeerSnapshot(peer.id, store: store)
            let state = try Self.currentPeerState(current, credentials: AgentPeerCredentials.credentialReads(peers))
            return .object(["status": .string("nothing_to_read"), "agent": .string(agent),
                "transport": .string("mcpHost"), "host": .string(row.id),
                "state": .string(state.rawValue), "state_detail": .string(state.detail),
                "read": .bool(false), "completed": .bool(false),
                "detail": .string("""
                    This contact answers in the same call that messages it, so there is no receipt to recover. Send again with app action agent.message; \
                    anything it says on its own arrives as an ordinary inbound turn.
                    """)])
        }
        let text = try Self.peerString(args.message?.text, "text", max: 64000)!
        let requested = try Self.peerString(args.conversationID, "conversation_id", max: 128, required: false)
        guard args.messageID == nil, args.taskID == nil else {
            throw AgentCommunicationError.invalid("a command-line agent takes text and conversation_id only")
        }
        if requested != nil, row.commandLine?.continuesConversations != true {
            throw AgentCommunicationError.invalid("""
                \(row.displayName)'s command line documents no way to continue a conversation, so every message to it is standalone; omit \
                conversation_id
                """)
        }
        if let requested, UUID(uuidString: requested) == nil {
            throw AgentCommunicationError.invalid("conversation_id must be the session UUID returned by this contact")
        }
        let session = requested ?? (row.commandLine?.continuesConversations == true && row.commandLine?.capturesThreadID != true
            ? UUID().uuidString.lowercased() : nil)
        return try await hostCommandRun(turn: turn, invocation: invocation, row: row, contact: peer, message: text, session: session,
                                    resuming: requested != nil, store: store, surface: surface,
                                    probe: !invocation.dryRun && text == AgentHostDirectory.probeText(appName: Self.appDisplayName))
    }
    func desktopRoute(args: PeerConversationArgs, peer: AgentPeerContact, agent: String, sending: Bool) throws -> JSONValue {
        guard args.conversationID == nil, args.messageID == nil, args.taskID == nil,
              args.reading?.offset == nil, args.reading?.maxChars == nil,
              let bundle = AgentPeerStore.desktopBundleID(peer.endpoint) else {
            throw AgentCommunicationError.invalid("desktop routes use visible app/conversation verification, not protocol receipt IDs or paging")
        }
        var target: [String: JSONValue] = ["app_bundle_id": .string(bundle)]
        if let label = peer.conversationLabel { target["conversation_label"] = .string(label) }
        // Desktop contacts send only; replies arrive through the app's authenticated inbound door.
        guard sending else {
            return .object(["status": .string("ok"), "agent": .string(agent), "transport": .string("desktop"),
                "operation": .string("read"), "target": .object(target),
                "opened": .bool(false), "read": .bool(false), "sent": .bool(false), "completed": .bool(false),
                "detail": .string(Self.desktopSendOnlyDetail)])
        }
        // The courier's answer comes back only through an MCP entry for this app in the contact's app. An app with its own route here (Grok
        // Bot's routine, a desktop chat) has none and answers only through that route, so a courier send would never get its answer back:
        // its contact moves to that route by one connect by name, as an ACP host's contact does.
        if let row = AgentHostDirectory.rows.first(where: {
            $0.bundleIDs.contains(bundle) && [AgentHostRow.Route.grokBot, .desktopChat].contains($0.route)
        }) {
            return .object(["status": .string("reconnect_required"), "agent": .string(agent), "sent": .bool(false), "completed": .bool(false),
                "detail": .string("""
                    \(row.displayName) answers only through its own route here, and this is an older desktop contact for its app, whose courier \
                    send would never get an answer back. Connect \(row.displayName) by name once (next_call) and follow its steps, then \
                    disconnect this desktop contact (\(agent)). Nothing was sent.
                    """),
                "remedy": Repair.remedy(owner: peer.name, nextCall: .object(["tool": .string("app"), "input": .object([
                    "action": .string("agent.connect"), "args": .object(["agent": .string(row.displayName)])])]),
                    tap: nil, instruction: "Connect this app by name with next_call, then send the message to that contact.")])
        }
        let text = try Self.peerString(args.message?.text, "text", max: 64000)!
        return .object(["status": .string("requires_interaction"),
            "agent": .string(agent), "transport": .string("desktop"),
            "operation": .string("message"), "target": .object(target),
            "target_is_untrusted_data": .bool(true), "sent": .bool(false), "completed": .bool(false),
            "automatic_action": .bool(false), "requested_text": .string(text),
            "detail": .string("""
                Internal desktop route plan. The app-owned conversation handler executes it through normal Mac permissions. This Core \
                projection has performed no interaction.
                """)])
    }
}
