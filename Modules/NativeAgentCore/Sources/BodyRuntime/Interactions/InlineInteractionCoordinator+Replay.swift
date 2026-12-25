import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
// Blueprint: | `InlineInteractionCoordinator+Replay.swift` | Resume approved turns and replay the admitted tool call |

extension InlineInteractionCoordinator {
    func startTurn(_ prompt: String, _ sessionID: String, _ hideUserBubble: Bool, _ turn: Turn, inHand: InHand? = nil) async throws -> Bool {
        let turn = try OwnLineDoor.dressed(turn, session: sessionID, dataRoot: dataRoot)
        let hideUserBubble = hideUserBubble || (AgentJob.isID(sessionID) && InlineInteraction.Continuation.continues(turn.run))
        guard let route = turn.envelope?.replyRoute, AgentBridgeCompletionRoute.Kind(surface: route.surface) != .local else {
            return try await platform.startLocalTurn(prompt, sessionID: sessionID, hideUserBubble: hideUserBubble, turn: turn, inHand: inHand)
        }
        let owner = try engine.resolve()
        try await owner.turnContinuationRuntime().continueInteractionCard(sessionID: sessionID, turn: turn, prompt: prompt)
        return true
    }

    func replayBlockedTool(_ toolName: String, _ argumentsJSON: String, _ sessionID: String, _ turn: Turn) async -> ReplayOutcome {
        guard case .object(var held)? = try? JSONValue.parse(Data(argumentsJSON.utf8))
        else { return .failed("the blocked call's arguments are no longer readable") }
        let undoing = toolName == "move_file" ? held.removeValue(forKey: "__undo_receipt") : nil
        let input = held
        let owner: NativeAgentEngine
        do { owner = try engine.resolve() }
        catch { return .failed(error.localizedDescription) }
        guard let origin = turn.envelope else {
            return .failed("The blocked call has no recorded origin. Review this card on its originating surface before continuing.")
        }
        let originSurface = origin.surface
        let approvalFiler = NativeAgentChatApprovalFiler(dataRoot: dataRoot)
        let gated = makeGatedToolDispatchClient(
            tools: owner.toolDispatchClient(
                enforceAppAutonomy: false
            ),
            jobStore: owner.agentJobs.store, fileAccess: "auto",
            approvalFiler: approvalFiler,
            dataRoot: dataRoot,
            tracePeerTurn: true
        )
        do {
            var replayTurn = turn
            replayTurn.verifiedSessionID = sessionID
            replayTurn.offeredTools = [toolName]
            let send: @Sendable (Turn) async throws -> JSONValue = { turn in
                try await gated.dispatch(tool: toolName, input: input, surface: originSurface, turn: turn, invocation: .init())
            }
            let result: JSONValue
            if let undoing {
                let call: [String: JSONValue] = ["action": .string("files.move"), "args": .object(input.filter { !$0.key.hasPrefix("__") })]
                result = try await AppToolExecutor.replayUndo(undoing, input: call, turn: replayTurn, root: dataRoot, host: nil) { serving, _ in
                    try await send(serving)
                }
            } else { result = try await send(replayTurn) }
            return .dispatched(try? result.serialize(pretty: false))
        } catch {
            return .failed("\(error)")
        }
    }
}
