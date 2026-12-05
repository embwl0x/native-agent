import SenseCore
import Foundation
import NativeAgentCore
import PersistenceCore
import MindCore
// Blueprint: | `SwiftToolDispatcher+PeerRouting.swift` | Message and read admission and transport selection |

extension SwiftToolDispatcher {
    func impl_agent_message(context: ActionContext, args: AgentMessageArgs) async throws -> JSONValue {
        let invocation = context.invocation, turn = context.turn
        var input = args.wire.merging(context.transportMetadata) { value, _ in value }
        try AgentMessageFiles.requireSupported(conversation: invocation.conversation, input, hasFiles: args.files?.isEmpty == false, dataRoot: dataRoot)
        if args.files?.isEmpty != false { input.removeValue(forKey: "files") }
        if let reply = try await HelperContact.message(conversation: invocation.conversation, input,
            call: turn.enclosingCall ?? invocation.deadlines.innermostCall) { return reply }
        try AgentRecipeStore.requireAvailable()
        try Self.peerKeys(context.transportMetadata, allowed: ["__session_id"])
        return try await peerConversation(turn: turn, invocation: invocation, args: .send(args),
                                          store: AgentPeerStore(dataRoot: dataRoot), session: context.transportMetadata["__session_id"]?.trimmedString, surface: context.surface)
    }

    func impl_agent_read(context: ActionContext, args: AgentReadArgs) async throws -> JSONValue {
        guard args.exchange == nil else {
            throw ToolFailureError("Open the exact exchange through its retained conversation.", argumentPath: "exchange", effects: .none)
        }
        try AgentRecipeStore.requireAvailable()
        try Self.peerKeys(context.transportMetadata, allowed: ["__session_id"])
        return try await peerConversation(turn: context.turn, invocation: context.invocation, args: .read(args),
                                          store: AgentPeerStore(dataRoot: dataRoot), session: context.transportMetadata["__session_id"]?.trimmedString, surface: context.surface)
    }

    private func peerConversation(turn: Turn, invocation: ChatToolInvocation, args: PeerConversationArgs,
                                  store: AgentPeerStore, session: String?, surface: String) async throws -> JSONValue {
        let sending = args.message != nil
        try Self.peerKeys(args.wire, allowed: sending
            ? ["agent", "text", "files", "conversation_id", "message_id", "task_id", "expects_reply"]
            : ["agent", "conversation_id", "message_id", "task_id", "limit", "offset", "max_chars", "text_offset", "source_version", "details", "page_size",
                "page_token", "status", "context_id", "history_length", "include_artifacts", "status_timestamp_after"])
        let agent = try Self.peerString(args.agent, "agent", max: 64)!
        guard agent.hasPrefix("peer:"), let peer = try store.list().first(where: { "peer:" + $0.id == agent }) else {
            throw AgentCommunicationError.invalid("""
                No exact peer:<id> match for \(agent) in \(store.fileURL.path). Read agent.contacts for the saved handle; if absent, read \
                agent.recipe, run agent.verify with its host name, then agent.connect to save the contact.
                """)
        }
        if invocation.dryRun, ![.acp, .desktopChat, .mcpHost, .a2a].contains(peer.transport) || ChatGPTDotIPCTransport.owns(peer)
            || peer.ability != nil {
            return .object(["status": .string("unchecked"), "dry_run": .bool(true), "sent": .bool(false), "agent": .string(agent),
                "detail": .string("\(peer.name) is not reached by a recipe this app can dry-run; nothing was checked or sent.")])
        }
        if let ability = peer.ability {
            guard !sending else {
                throw ToolFailureError("\(peer.name) is reached through your ability \(ability): message it with agent and text, without protocol ids.",
                                       argumentPath: "agent", effects: .none)
            }
            return .object(["status": .string("nothing_to_read"), "completed": .bool(false),
                "detail": .string("Its answers land in your conversation with it; there is nothing more to read here.")])
        }
        if !ChatGPTDotIPCTransport.owns(peer), args.reading?.textOffset != nil || args.reading?.sourceVersion != nil {
            throw AgentCommunicationError.invalid("text_offset and source_version are Dot-only. Omit them when reading this contact.")
        }
        let listingFields: Set<String> = ["page_size", "page_token", "status", "context_id", "history_length", "include_artifacts", "status_timestamp_after"]
        if peer.transport == .grokBot {
            return try grokRoute(turn: turn, invocation: invocation, session: session, args: args, peer: peer, sending: sending)
        }
        if !Set(args.wire.keys).isDisjoint(with: listingFields) {
            guard peer.transport == .a2a, !sending, args.taskID == nil else {
                throw AgentCommunicationError.invalid("A2A listing filters require agent_read without task_id")
            }
        }
        if peer.transport == .desktopChat {
            guard args.messageID == nil, args.taskID == nil,
                  let bundle = AgentPeerStore.desktopBundleID(peer.endpoint) else {
                throw AgentCommunicationError.invalid("This contact takes text and conversation_id only.")
            }
            guard sending else {
                var plan: [String: JSONValue] = ["status": .string("desktop_chat_read"), "peer_id": .string(peer.id), "app_bundle_id": .string(bundle)]
                if let thread = try Self.peerString(args.conversationID, "conversation_id", max: 480, required: false) { plan["conversation_id"] = .string(thread) }
                return .object(plan)
            }
            var plan: [String: JSONValue] = ["status": .string("desktop_chat_send"), "peer_id": .string(peer.id),
                "app_bundle_id": .string(bundle), "text": .string(try Self.peerString(args.message?.text, "text", max: 64000)!)]
            if let thread = try Self.peerString(args.conversationID, "conversation_id", max: 480, required: false) { plan["conversation_id"] = .string(thread) }
            if invocation.dryRun { plan["dry_run"] = .bool(true) }
            return .object(plan)
        }
        if peer.transport == .acp {
            let conversationID = try Self.peerString(args.conversationID, "conversation_id", max: 1024, required: false)
            guard sending || invocation.internalRead && turn.envelope?.workIdentity == "contact.reply.read" && conversationID != nil else {
                return .object(["status": .string("nothing_to_read"), "completed": .bool(false),
                    "detail": .string("The answer returns with the message; there is no saved answer to recover here.")])
            }
            guard args.messageID == nil, args.taskID == nil else {
                throw AgentCommunicationError.invalid("This contact takes text and conversation_id only.")
            }
            return try await hostACPRun(turn: turn, invocation: invocation, contact: peer,
                                        message: sending ? Self.peerString(args.message?.text, "text", max: 64000) : nil,
                                        conversationID: conversationID,
                                        store: store, surface: surface)
        }
        if peer.transport == .mcpHost {
            return try await hostContactRoute(turn: turn, invocation: invocation, args: args, peer: peer, agent: agent, sending: sending,
                                          store: store, surface: surface)
        }
        if peer.transport == .desktop {
            return try desktopRoute(args: args, peer: peer, agent: agent, sending: sending)
        }
        return try await peerExchange(turn: turn, invocation: invocation, args: args, peer: peer, agent: agent, sending: sending, store: store)
    }

    static func peerKeys(_ args: [String: JSONValue], allowed: Set<String>) throws {
        let unknown = Set(args.keys).subtracting(allowed).sorted()
        guard unknown.isEmpty else {
            throw ToolFailureError("Agent communication: unsupported fields: " + unknown.joined(separator: ", ") + ".",
                                   argumentPath: unknown.first, effects: .none)
        }
    }
    static func peerString(_ text: String?, _ key: String, max: Int, required: Bool = true) throws -> String? {
        guard let text else {
            if required { throw AgentCommunicationError.invalid("missing \(key)") }
            return nil
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              text.utf8.count <= max else { throw AgentCommunicationError.invalid("invalid \(key)") }
        return text
    }
}
