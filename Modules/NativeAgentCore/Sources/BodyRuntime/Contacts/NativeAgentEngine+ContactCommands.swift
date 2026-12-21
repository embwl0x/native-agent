import MindCore
import Foundation
import NativeAgentCore
import DeskCore
import PersistenceCore
// Blueprint: | `NativeAgentEngine+ContactCommands.swift` | User-initiated sends, atomic held-message replacement and original-scope Stop |

extension NativeAgentEngine {
    public func sendContactMessage(agent: String, text: String, session: String, root: URL, conversation: String? = nil,
                                   turn: Turn) async -> (receipt: JSONValue?, failure: String?) {
        await sendContactMessage(agent: agent, text: text, session: session, root: root, conversation: conversation, turn: turn, resend: nil)
    }

    private func sendContactMessage(agent: String, text: String, session: String, root: URL, conversation: String?,
                                    turn: Turn, resend: UserInitiatedSend.Resend?) async -> (receipt: JSONValue?, failure: String?) {
        let tools = toolDispatchClient(enforceAppAutonomy: false)
        let chain = makeGatedToolDispatchClient(tools: tools, jobStore: agentJobs.store, fileAccess: "auto", dataRoot: root, verifiedSessionId: session)
        var input: [String: JSONValue] = ["agent": .string(agent), "text": .string(text)]
        if let conversation { input["conversation"] = .string(conversation) }
        let sendInput = input
        var turn = turn
        turn.verifiedSessionID = session
        turn.userInitiatedSend = UserInitiatedSend(agent: agent, text: text, resend: resend)
        do {
            let result = try await chain.dispatch(tool: "agent_message", input: sendInput, surface: "chat", turn: turn, invocation: .init())
            guard case .object(let fields) = result else { return (nil, "Nothing came back from the send.") }
            if fields["queued"] == .bool(true) { return (result, nil) }
            if fields["sent"] == .bool(true), fields["state"] != .string("attention") { return (result, nil) }
            if case .string(let detail)? = fields["detail"], !detail.isEmpty { return (result, detail) }
            return (result, "The send wasn't confirmed.")
        } catch {
            return (nil, error.localizedDescription)
        }
    }

    @concurrent public func resendContactMessage(agent: String, record: String, item: String, displayedScope: String) async throws
        -> (receipt: JSONValue?, failure: String?) {
        let root = dataRoot
        let store = AgentConversationStore(dataRoot: root)
        guard let row = try store.records(reconcilingApprovals: false).first(where: { $0.id == record && $0.agent == agent }) else {
            throw AgentConversationStore.Failure.movedOn
        }
        if let id = row.replacement(of: item) {
            return (AgentConversationView.readMessage(row, id: id, agent: agent, dataRoot: root),
                "This held message already has a replacement. Read its receipt before taking another action.")
        }
        let held = try row.heldForResend(item)
        guard held.scopeSessionID != nil || row.scopeSessionID == displayedScope else { throw AgentConversationStore.Failure.movedOn }
        let scope = held.scopeSessionID ?? displayedScope
        guard !scope.isEmpty else { throw AgentConversationStore.Failure.movedOn }
        let turn = TurnRequest(message: held.text, sessionID: scope, surface: "native_actions",
            envelope: .personOnMac("mac_ui:contact.send")).turn(dataRoot: root)
        let send = await sendContactMessage(agent: agent, text: held.text, session: scope, root: root,
            conversation: agent.hasPrefix("bot:") ? nil : record, turn: turn, resend: .init(record: record, item: item))
        guard send.failure != nil, send.receipt?.objectValue?["message_facts"] == nil,
              let current = try? store.records(reconcilingApprovals: false).first(where: { $0.id == record && $0.agent == agent }),
              let id = current.replacement(of: item) else { return send }
        return (AgentConversationView.readMessage(current, id: id, agent: agent, dataRoot: root), send.failure)
    }

    public func stopContactMessage(agent: String, record: String, session: String, root: URL) async -> String? {
        let tools = toolDispatchClient(enforceAppAutonomy: false)
        let chain = makeGatedToolDispatchClient(tools: tools, jobStore: agentJobs.store, fileAccess: "auto", dataRoot: root, verifiedSessionId: session)
        var turn = Turn(dataRoot: root, session: session)
        turn.envelope = .personOnMac("mac_ui:contact.stop")
        turn.verifiedSessionID = session
        do {
            let result = try await chain.dispatch(tool: "agent_cancel",
                input: ["agent": .string(agent), "conversation": .string(record)], surface: "chat", turn: turn, invocation: .init())
            guard case .object(let fields) = result else { return "Nothing came back from the stop." }
            if fields["stop_state"] != nil { return nil }
            if case .string(let detail)? = fields["detail"], !detail.isEmpty { return detail }
            return "The stop didn't go through."
        } catch {
            return error.localizedDescription
        }
    }
}

extension NativeAgentEngine {
    public static func makeAgentBridge(engine: @escaping @Sendable () -> NativeAgentEngine) -> ClaudeBridgeRuntime {
        ClaudeBridgeRuntime(port: EngineClaudeBridgePort(engine: engine))
    }
}

private struct EngineClaudeBridgePort: ClaudeBridgeRuntimePort {
    let engine: @Sendable () -> NativeAgentEngine
    var dataRoot: URL { engine().dataRoot }
    var cognition: NativeCognitionRuntime? { engine().cognition }
    var contextFlow: NativeContextFlowRuntime { engine().contextFlow }
    var tasks: AgentContactTasks { engine().agents.tasks }
    var preferredPersona: String? { PersonaSelection.current() }
    var preferredSessionID: String? { UserDefaults.standard.string(forKey: "activeChatSessionId") }
    func chatClient() -> TurnRunner { engine().chatClient(profile: .bridge) }
    func toolClient(verifiedSessionID: String?) -> any ToolDispatchClient {
        let engine = engine()
        return engine.bridgeToolDispatchClient(approvalFiler: NativeAgentChatApprovalFiler(dataRoot: engine.dataRoot),
                                               verifiedSessionId: verifiedSessionID)
    }
    func completionSender(dataRoot: URL) -> any AgentBridgeCompletionSending { engine().ports.completionSender(dataRoot, engine) }
    func receiveGrok(_ reply: GrokReplyInput, principal: AgentBridgePrincipal, dataRoot: URL) async throws {
        try await engine().agents.grok.receive(reply, principal: principal, dataRoot: dataRoot,
                                              continuation: engine().agents.continuation)
    }
    func publishChatTurnCompleted(sessionID: String?) async {
        await MainActor.run { ChatTurnCompleted.post(sessionID: sessionID) }
    }
}
