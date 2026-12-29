import Foundation
import NativeAgentShared
import MindCore
import DeskCore
import ProviderRouting
import PersistenceCore
import NativeAgentCore
import SenseCore
// Blueprint: | `AgentContacts.swift` | Engine-owned contact tasks and execution across peer doors and continuations. |

public final class AgentContacts: Sendable {
    private let dataRoot: URL
    private let engine: NativeAgentEngine.Reference

    public func ownLineDoor() -> OwnLineDoor { OwnLineDoor(dataRoot: dataRoot, engine: engine) }

    package func helperDoor(for bot: BotDefinition) -> HelperContact.Door {
        HelperContact.Door(name: PersonaCompiler.agentDisplayName(dataRoot: dataRoot), conversationID: ContactThread.session(
            owner: bot.sessionID)) { [self] text, call in
            let owner = bot.sessionID
            let principal = AgentBridgePrincipal(id: owner, peerID: owner,
                elevated: PeerTrust.ownerTrusts("peer:" + owner, dataRoot: dataRoot),
                displayName: bot.name, localHelperID: bot.id)
            let request = UUID().uuidString
            let context = "mcp-" + owner
            let turn = AgentContactTurn(taskID: request, context: context,
                requestID: request, principal: principal, parts: [.text(text)],
                attribution: MessageAttribution(.helper(id: bot.id.uuidString), relay: .init(surface: AgentBridgeSurface.id, conversationID: context),
                                                displayName: bot.name))
            do {
                let outcome = try await AgentContactRuntime.run(turn, client: engine.resolve().chatClient(profile: .bridge), dataRoot: dataRoot,
                    emit: { _ in call?.moved() })
                let reply = outcome.parts.compactMap { if case .text(let text) = $0 { text } else { nil } }.joined(separator: "\n")
                let input = outcome.acceptedRunID.map { MessageFacts.evidence("recipient_turn_input", $0) }
                let read = outcome.state == .completed && !reply.isEmpty
                    ? outcome.acceptedRunID.map { MessageFacts.evidence("recipient_turn_answer", $0) } : nil
                var fields: [String: JSONValue] = ["status": .string(outcome.state.rawValue),
                    "conversation_id": .string(principal.storedConversation(turn.context)),
                    "message_facts": MessageFacts.project(id: request, accepted: input, reached: input, read: read),
                    "detail": outcome.detail.map(JSONValue.string) ?? .null]
                if outcome.state == .completed {
                    fields["reply"] = .string(reply)
                    fields["parts"] = try JSONValue.fromEncodable(outcome.parts)
                }
                return .object(fields)
            }
        }
    }
    public let tasks: AgentContactTasks
    public let desktop: DesktopAgentConversationRoute
    public let humanReplies: HumanConversationReplies
    public let grok: GrokInboundReply
    public let continuation: AgentConversationContinuation
    public let dotTransport: ChatGPTDotIPCTransport
    private let dot: ChatGPTDotConversation

    public func refreshDotSession(_ sessionID: String) async -> Bool {
        guard sessionID.hasPrefix(ChatSessionRetention.contactPrefix) else { return false }
        return (try? await dot.refresh(sessionID: sessionID)) ?? false
    }

    static func savedReply(owner: String, name: String, text: String) -> FramedReply {
        if FramedReply.routed.contains(owner) {
            return FramedReply(header: BridgeRoutingPrefix.encode("", sender: owner), body: ReplyText(text))
        }
        return FramedReply(header: "[\(name)\(FramedReply.notice)\n", body: ReplyText(AgentBridgeSurface.quotingImpersonation(text)))
    }

    init(dataRoot: URL, engine: NativeAgentEngine.Reference, hasBody: Bool, completionSender: any AgentBridgeCompletionSending) {
        self.dataRoot = dataRoot
        self.engine = engine
        let dot = ChatGPTDotConversation(dataRoot: dataRoot, engine: engine)
        self.dot = dot
        let dotTransport = ChatGPTDotIPCTransport(dataRoot: dataRoot, hasBody: hasBody) { turn, root, peer, messages, sent, asked in
            try await dot.conversation(turn: turn, root: root, peer: peer, messages: messages, sent: sent, asked: asked)
        }
        self.dotTransport = dotTransport
        tasks = AgentContactTasks(dataRoot: dataRoot) { turn, emit in
            try await AgentContactRuntime.run(turn, client: engine.resolve().chatClient(profile: .bridge), dataRoot: dataRoot,
                completionSender: completionSender, emit: emit)
        }
        desktop = DesktopAgentConversationRoute(engine: engine, dataRoot: dataRoot)
        humanReplies = HumanConversationReplies(dataRoot: dataRoot, sender: completionSender) { id, expected, text, run, turn in
            let client = try engine.resolve().chatClient(profile: .background)
            try await client.appendHumanConversationReply(sessionID: id, expectedLastMessageID: expected,
                                                          text: text, runID: run, turn: turn)
        }
        grok = GrokInboundReply(engine: engine)
        continuation = AgentConversationContinuation(dataRoot: dataRoot, engine: engine, grok: grok, dot: dot, dotTransport: dotTransport,
                                                     completionSender: completionSender)
    }
}
