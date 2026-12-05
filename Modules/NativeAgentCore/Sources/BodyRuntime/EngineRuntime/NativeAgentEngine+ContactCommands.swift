import MindCore
import Foundation
import NativeAgentCore
import DeskCore
import PersistenceCore
// Blueprint: | `NativeAgentEngine+ContactCommands.swift` | User-initiated sends, original-scope Stop and held-message withdrawal |

/// Only composer click or Return marks `UserInitiatedSend`; user-authored sends still traverse the shared gated contact machinery.
extension NativeAgentEngine {
    public func sendContactMessage(agent: String, text: String, session: String, root: URL, conversation: String? = nil,
                                   turn: Turn) async -> (receipt: JSONValue?, failure: String?) {
        let tools = toolDispatchClient(enforceAppAutonomy: false)
        // No approval filer: this thread cannot show a raised card.
        let chain = makeGatedToolDispatchClient(tools: tools, jobStore: agentJobs.store, fileAccess: "auto", dataRoot: root, verifiedSessionId: session)
        var input: [String: JSONValue] = ["agent": .string(agent), "text": .string(text)]
        if let conversation { input["conversation"] = .string(conversation) }
        let sendInput = input
        // The composer or verified phone ingress owns the origin; a shared send never makes it local.
        var turn = turn
        turn.verifiedSessionID = session
        turn.userInitiatedSend = UserInitiatedSend(agent: agent, text: text)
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

    /// Use the shared cancellation chain; return nil only when the thread records its stop outcome.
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

    @discardableResult
    public func withdrawContactMessage(_ item: String, record: String, root: URL) async throws -> AgentConversationRecord {
        try await Task.detached(priority: .userInitiated) {
            let store = AgentConversationStore(dataRoot: root)
            guard let row = try store.records().first(where: { $0.id == record }) else {
                throw ToolFailureError("The held message's conversation is unavailable. Preserve its saved record and repair the conversation store.",
                    effects: .none)
            }
            return try store.update(id: record, operationID: row.operationID, touch: false) {
                if let queued = $0.queued?.first(where: { $0.id == item }), queued.held == nil {
                    throw ToolFailureError("The old message is no longer held; its current state was preserved. Read the conversation before changing it.",
                        effects: .none)
                }
                $0.queued?.removeAll { $0.id == item && $0.held != nil }
                if $0.queued?.isEmpty == true { $0.queued = nil }
            }
        }.value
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
    func chatClient() -> SwiftNativeChatOrchestrationClient { engine().chatClient(profile: .bridge) }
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
