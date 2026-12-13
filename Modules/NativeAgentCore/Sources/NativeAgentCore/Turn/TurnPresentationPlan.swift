import Foundation
import NativeAgentShared
import Synchronization
// Blueprint: | `TurnPresentationPlan.swift` | Hold and edit the running turn's declared plan until settlement |

package final class TurnPresentationPlan: TurnPart, Sendable {
    package static let unset: TurnPresentationPlan? = nil
    private let steps = Mutex<[TurnFace.PlanStep]?>([])

    package enum Edit: Sendable {
        case replace([String])
        case advance
        case update(done: Set<Int>, start: Int?, drop: Set<Int>)
    }

    package init() {}

    package var current: [TurnFace.PlanStep] { steps.withLock { $0 ?? [] } }

    package func finish() -> Bool {
        steps.withLock { steps in
            let hadPlan = steps?.isEmpty == false
            steps = nil
            return hadPlan
        }
    }

    package func apply(_ edit: Edit) throws -> (plan: [TurnFace.PlanStep], changed: Bool) {
        try steps.withLock { steps in
            guard let current = steps else {
                throw ToolFailureError("turn.plan needs the caller's running turn.", effects: .none,
                                       code: "no_running_turn", status: .refused)
            }
            let next = try Self.edited(current, by: edit)
            steps = next
            return (next, next != current)
        }
    }

    private static func edited(_ current: [TurnFace.PlanStep], by edit: Edit) throws -> [TurnFace.PlanStep] {
        switch edit {
        case .replace(let phrases):
            guard (1...12).contains(phrases.count) else { throw invalid("Give steps as a list of 1 to 12 short phrases.") }
            return try phrases.enumerated().map { index, phrase in
                guard phrase.count <= 80, let text = TurnPresentationReducer.sanitized(phrase), text.count <= 80 else {
                    throw invalid("Step \(index + 1) needs a nonblank phrase of at most 80 characters.")
                }
                return .init(id: UUID().uuidString, text: text, state: index == 0 ? .doing : .pending)
            }
        case .advance:
            guard !current.isEmpty else { throw invalid("Set steps before updating the plan.") }
            guard let doing = current.firstIndex(where: { $0.state == .doing }) else {
                throw invalid("No step is doing. Use start to begin a pending step.")
            }
            let next = current.indices.dropFirst(doing + 1).first { current[$0].state == .pending }
                ?? current.firstIndex { $0.state == .pending }
            return try edited(current, by: .update(done: [doing + 1], start: next.map { $0 + 1 }, drop: []))
        case .update(let done, let start, let drop):
            guard !current.isEmpty else { throw invalid("Set steps before updating the plan.") }
            let starting = Set(start.map { [$0] } ?? [])
            guard done.union(drop).union(starting).allSatisfy((1...current.count).contains) else {
                throw invalid("Step numbers must be between 1 and \(current.count).")
            }
            guard done.isDisjoint(with: drop), done.union(drop).isDisjoint(with: starting) else {
                throw invalid("Give each step only one of done, start, or drop in a call.")
            }
            if let start, [.done, .dropped].contains(current[start - 1].state) {
                throw invalid("Start a pending or doing step.")
            }
            return current.enumerated().map { index, step in
                let number = index + 1
                let state: TurnFace.PlanStep.State
                if done.contains(number) { state = .done }
                else if drop.contains(number) { state = .dropped }
                else if start == number { state = .doing }
                else if start != nil, step.state == .doing { state = .pending }
                else { state = step.state }
                return .init(id: step.id, text: step.text, state: state)
            }
        }
    }

    private static func invalid(_ message: String) -> ToolFailureError {
        ToolFailureError(message, effects: .none, code: "invalid_plan", status: .refused)
    }
}
