import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `AppToolExecutor+TurnPlan.swift` | Bind plan edits to the caller's live turn and refresh its face |

extension AppToolExecutor {
    static func isTurnPlanCall(_ tool: String, input: JSONValue) -> Bool {
        switch tool.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "turn.plan", "turn_plan": return true
        case "app": return JSONValue.trimmedStringOrEmpty(input.objectValue?["action"]).lowercased() == "turn.plan"
        default: return false
        }
    }

    @MainActor
    func runTurnPlan(input: [String: JSONValue], turn: Turn) -> JSONValue {
        guard let session = turn.verifiedSessionID ?? turn.session,
              let plan = turn[TurnPresentationPlan.self],
              (try? ChatCancelFlag.requireStop(on: turn, sessionId: session)) != nil else {
            return ChatToolOutcome.refusedBeforeRunning(code: "no_running_turn",
                detail: "turn.plan needs the caller's running turn.")
        }
        do {
            let result = try plan.apply(Self.planEdit(input))
            if result.changed { NativeAgentEngine.forRoot(turn.dataRoot).turns.runtime.faceDidChange?() }
            let detail = result.plan.enumerated().map { index, step in
                "\(index + 1). \(step.state.rawValue) · \(step.text)"
            }.joined(separator: "\n")
            return .object(["status": .string("ok"), "effects": .string("none"), "detail": .string(detail)])
        } catch {
            return ChatToolOutcome.failure(error: error, tool: "turn_plan")
        }
    }

    private static func planEdit(_ input: [String: JSONValue]) throws -> TurnPresentationPlan.Edit {
        func invalid(_ message: String) -> ToolFailureError {
            ToolFailureError(message, effects: .none, code: "invalid_plan", status: .refused)
        }
        func numbers(_ key: String) throws -> Set<Int> {
            guard let value = input[key] else { return [] }
            guard let items = value.arrayValue else { throw invalid("\(key) takes a list of step numbers.") }
            return try Set(items.map { item in
                guard let step = item.exactIntegerValue else { throw invalid("\(key) takes whole step numbers.") }
                return step
            })
        }

        let hasUpdate = ["done", "start", "drop"].contains { input[$0] != nil }
        if let steps = input["steps"] {
            guard input["advance"] == nil, !hasUpdate else { throw invalid("Pass steps by itself to set or replace the plan.") }
            guard let phrases = steps.arrayValue else { throw invalid("Give steps as a list of short phrases.") }
            return try .replace(phrases.map { phrase in
                guard let text = phrase.stringValue else { throw invalid("Each step must be a short phrase.") }
                return text
            })
        }
        if let advance = input["advance"] {
            guard advance == .bool(true), !hasUpdate else { throw invalid("Pass advance:true by itself to move one step.") }
            return .advance
        }
        let done = try numbers("done")
        let drop = try numbers("drop")
        let start = input["start"]?.exactIntegerValue
        guard input["start"] == nil || start != nil else { throw invalid("start takes one whole step number.") }
        guard !done.isEmpty || !drop.isEmpty || start != nil else {
            throw invalid("Pass steps, advance:true, or at least one step number in done, start, or drop.")
        }
        return .update(done: done, start: start, drop: drop)
    }
}
