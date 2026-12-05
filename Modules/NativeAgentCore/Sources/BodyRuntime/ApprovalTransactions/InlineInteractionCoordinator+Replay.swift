import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
// Blueprint: | `InlineInteractionCoordinator+Replay.swift` | Resume approved turns and replay the admitted tool call |

extension InlineInteractionCoordinator {
    func startTurn(_ prompt: String, _ sessionID: String, _ hideUserBubble: Bool, _ turn: Turn) async throws -> Bool {
        guard let route = turn.envelope?.replyRoute, AgentBridgeCompletionRoute.Kind(surface: route.surface) != .local else {
            return try await platform.startLocalTurn(prompt, sessionID: sessionID, hideUserBubble: hideUserBubble, turn: turn)
        }
        let owner = try engine.resolve()
        try await owner.turnContinuationRuntime().continueInteractionCard(sessionID: sessionID, turn: turn, prompt: prompt)
        return true
    }

    func replayBlockedTool(_ toolName: String, _ argumentsJSON: String, _ sessionID: String, _ turn: Turn) async -> ReplayOutcome {
        guard case .object(let input)? = try? JSONValue.parse(Data(argumentsJSON.utf8))
        else { return .failed("the blocked call's arguments are no longer readable") }
        let owner: NativeAgentEngine
        do { owner = try engine.resolve() }
        catch { return .failed(error.localizedDescription) }
        // Bind the card’s recorded origin and surface so remote restrictions cannot become local authority during replay.
        guard let origin = turn.envelope else {
            return .failed("The blocked call has no recorded origin. Review this card on its originating surface before continuing.")
        }
        let originSurface = origin.surface
        let approvalFiler = NativeAgentChatApprovalFiler(dataRoot: dataRoot)
        let gated = makeGatedToolDispatchClient(
            tools: owner.toolDispatchClient(
                // Resolve autonomy once at the outer gate; reconstructed origin must not trigger another decision.
                enforceAppAutonomy: false
            ),
            jobStore: owner.agentJobs.store, fileAccess: "auto",
            approvalFiler: approvalFiler,
            dataRoot: dataRoot,
            tracePeerTurn: true
        )
        // Rehydrate only the replayed tool so it is available without admitting siblings.
        do {
            var replayTurn = turn
            replayTurn.verifiedSessionID = sessionID
            replayTurn.offeredTools = [toolName]
            let result = try await gated.dispatch(tool: toolName, input: input, surface: originSurface, turn: replayTurn, invocation: .init())
            return .dispatched(try? result.serialize(pretty: false))
        } catch {
            // Report thrown calls as incomplete so the resolver cannot record a replay that never happened.
            return .failed("\(error)")
        }
    }
}
