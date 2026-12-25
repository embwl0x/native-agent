import DeskCore
import Foundation
import MacNerves
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `DoorPipeline+Hand.swift` | Where a call meets the hand that stands before its verb: only the agent's own call does, never a card's replay, another's call or a call from inside that hand; the hand itself gets no decision and no reach, each act in it is decided as its own |

extension DoorPipeline {
    func hand(before input: [String: JSONValue], turn: Turn, invocation: ChatToolInvocation) throws -> Hand.Run? {
        guard let action = input["action"]?.stringValue, turn.personAct == nil, policy.approvedReplay == nil, turn[DreamPart.Key.self] == nil,
              turn.abilityID != nil || turn.admission != nil || turn.envelope?.workIdentity?.hasPrefix("carry.") == true,
              TurnAssembly.isAgentItself(turn), !invocation.internalRead, !invocation.passiveObservation, input["__undo_receipt"] == nil,
              let hand = try ActionCatalogue.read(dataRoot: dataRoot, turn: turn).hand(for: action),
              hand.id != turn.abilityID, !Hand.Run.inside(hand.verb, turn: turn) else { return nil }
        let call = ToolNameAliases.doorCall("app", input), args = call["args"] ?? .null
        guard args == .null || args.objectValue != nil, NativeAgentSecretRedactor.secretPath(args) == nil else { return nil }
        return Hand.Run(hand, call: call, caller: turn)
    }

    func serve(_ run: Hand.Run, input: [String: JSONValue], surface: String, turn: Turn, invocation: ChatToolInvocation) async throws -> JSONValue {
        let turn = turn.with(\.verifiedSessionID, policy.verifiedSessionId ?? turn.verifiedSessionID)
        let checked = await securityCenter.evaluateTool(tool: "app", input: MacInjectionArgRedaction.redacted(tool: "app", input: input, turn: turn),
            origin: .currentTurn(turn: turn, surface: surface), enforceAutonomy: false, turn: turn)
        invocation[ChatToolDispatchTracer.CheckedRisk.self]?(turn.act, "app", checked)
        let admission = SecurityToolAdmission(
            envelope: Self.securityEnvelope(checked, decision: .allow, reason: "The hand \(run.hand.id) adds no reach; each act inside it is decided on its own."),
            tool: "app", input: ChatToolSessionInjection.apply(turn: turn, toolName: "app", input: input), surface: surface, turn: turn)
        var invocation = invocation
        invocation[AdmittingDoor.self] = self
        return try await endpoint.executeAdmitted(consume admission, invocation: policy.scoping(invocation))
    }
}
