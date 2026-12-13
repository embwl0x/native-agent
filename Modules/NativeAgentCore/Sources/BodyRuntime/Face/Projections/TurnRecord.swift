import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `TurnRecord.swift` | `TurnRecord`: one turn's record as a view reads it (its declared plan as `turn.plan` holds it, its steps gathered by their stable ids across every face of the turn, each with the agent's own title when it named the step, with the outcomes their receipts gave and when each was first seen finished, the newest 50 kept and at least as many earlier as it saw counted, the ids it let go bounded to as many as it keeps, what is answering, its clock from the lifecycle owner, when the record last moved), settled when the turn ends, and the one message (`Moved`) that says which of its parts moved (`turn.step`, `turn.plan`) and whether it ended |

struct TurnRecord: Sendable, Equatable {
    enum State: String, Sendable { case pending, running, done, failed, dropped, unconfirmed }

    struct Line: Sendable, Equatable {
        let id: String
        let text: String
        let state: State
        let said: String
        var startedAt: Date?
        var endedAt: Date? = nil
        var title: String? = nil
    }

    struct Clock: Sendable, Equatable {
        let startedAt: Date
        let endedAt: Date?
        let ended: Bool
    }

    struct Moved: NotificationCenter.AsyncMessage {
        typealias Subject = NSObject
        let root: String
        let turn: String
        let signals: [String]
        let ended: Bool
    }

    static let action = "turn.record"
    static let tool = "turn_record"
    static let stepSignal = "turn.step"
    static let planSignal = "turn.plan"
    static let stepsKept = 50

    static func names(_ action: String) -> Bool {
        action.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == Self.action
    }

    let turn: String
    let session: String
    var phase: TurnPresentationPhase?
    var ended = false
    var startedAt: Date?
    var endedAt: Date?
    var answering: String?
    var doing: String?
    var plan: [Line] = []
    var steps: [Line] = []
    var earlier = 0
    var passed: [String] = []
    var movedAt: Date

    init(turn: String, session: String, at now: Date) {
        self.turn = turn
        self.session = session
        movedAt = now
    }

    func folded(_ face: TurnFace, clock: Clock?, at now: Date) -> TurnRecord {
        var next = self
        next.phase = face.phase ?? phase
        let clockEnded = clock?.ended == true || face.phase?.isTerminal == true || face.card?.isTerminal == true
        next.startedAt = clock?.startedAt ?? face.card?.clock.startedAt ?? startedAt
        next.endedAt = clock?.endedAt ?? face.card?.clock.endedAt ?? endedAt
        next.answering = face.answering
        next.doing = face.liveLine
        let declared = face.plan.enumerated().map { index, step in
            var line = Self.line(step, index)
            if line.state == .running {
                let before = plan.indices.contains(index) ? plan[index] : nil
                line.startedAt = before?.state == .running && before?.text == line.text ? before?.startedAt : now
            }
            return line
        }
        if !declared.isEmpty { next.plan = declared }
        let present = Set(face.steps.map(\.id))
        next.steps = steps.map { line in
            line.state == .running && !present.contains(line.id)
                ? Line(id: line.id, text: line.text, state: .unconfirmed, said: "Outcome unconfirmed", startedAt: line.startedAt, endedAt: now,
                       title: line.title)
                : line
        }
        for step in face.steps.reversed() {
            var line = Self.line(step)
            if let index = next.steps.firstIndex(where: { $0.id == step.id }) {
                line.endedAt = line.state == .running ? nil : next.steps[index].endedAt ?? now
                next.steps[index] = line
            } else if !passed.contains(step.id) {
                line.endedAt = line.state == .running ? nil : now
                next.steps.append(line)
            }
        }
        if next.steps.count > Self.stepsKept {
            let cut = next.steps.count - Self.stepsKept
            next.passed = Array((next.passed + next.steps.prefix(cut).map(\.id)).suffix(Self.stepsKept))
            next.earlier += cut
            next.steps.removeFirst(cut)
        }
        return ended || clockEnded ? next.settled(at: now) : next
    }

    func settled(at now: Date) -> TurnRecord {
        var record = self
        record.ended = true
        record.endedAt = endedAt ?? now
        record.answering = nil
        record.doing = nil
        record.plan = plan.map { $0.state == .running ? Line(id: $0.id, text: $0.text, state: .unconfirmed,
                                                             said: "Unfinished when the turn ended", startedAt: $0.startedAt) : $0 }
        record.steps = steps.map { $0.state == .running ? Line(id: $0.id, text: $0.text, state: .unconfirmed,
                                                               said: "Outcome unconfirmed", startedAt: $0.startedAt, endedAt: now, title: $0.title) : $0 }
        return record
    }

    func moved(from prior: TurnRecord?) -> [String] {
        var signals: [String] = []
        if prior?.steps != steps || prior?.earlier != earlier || prior?.ended != ended || prior?.answering != answering
            || prior?.phase != phase || prior?.doing != doing || prior?.startedAt != startedAt || prior?.endedAt != endedAt {
            signals.append(Self.stepSignal)
        }
        if prior?.plan != plan { signals.append(Self.planSignal) }
        return signals
    }

    private static func line(_ step: TurnFace.PlanStep, _ index: Int) -> Line {
        let id = "plan-\(index + 1)"
        return switch step.state {
        case .pending: Line(id: id, text: step.text, state: .pending, said: "To do", startedAt: nil)
        case .doing: Line(id: id, text: step.text, state: .running, said: "Doing now", startedAt: nil)
        case .done: Line(id: id, text: step.text, state: .done, said: "Marked done", startedAt: nil)
        case .dropped: Line(id: id, text: step.text, state: .dropped, said: "Dropped", startedAt: nil)
        }
    }

    private static func line(_ step: TurnFace.Step) -> Line {
        let said = PartFace.turnSteps([step]).allRows.first?.value ?? "Outcome unconfirmed"
        let state: State = switch (step.isRunning, step.disposition, step.outcome) {
        case (true, _, _): .running
        case (false, .withdrawnBeforeStart?, _), (false, .stoppedBeforeStart?, _), (false, .stopped?, _): .dropped
        case (false, .failedWithoutEffect?, _): .failed
        case (false, .landed?, _): .done
        case (false, .noEffect?, _), (false, .effectsUnconfirmed?, _), (false, .effectRecorded?, _): .unconfirmed
        case (false, nil, .ok?): .done
        case (false, nil, .refused?), (false, nil, .failed?): .failed
        case (false, nil, nil): .unconfirmed
        }
        return Line(id: step.id, text: step.text, state: state, said: said, startedAt: step.startedAt, title: step.title)
    }

    func json(at now: Date) -> JSONValue {
        func stamp(_ date: Date?) -> JSONValue { date.map { .string(LiveFaces.stamp($0)) } ?? .null }
        func seconds(_ from: Date?, _ to: Date) -> JSONValue {
            from.map { .int(Int64(MacChatTurnCardModel.Clock.wholeSeconds(to.timeIntervalSince($0)))) } ?? .null
        }
        func lines(_ list: [Line], from first: Int) -> [JSONValue] {
            list.enumerated().map { index, line in
                var fields: [String: JSONValue] = ["id": .string(line.id), "n": .int(Int64(first + index)), "text": .string(line.text),
                                                   "state": .string(line.state.rawValue), "said": .string(line.said),
                                                   "started_at": stamp(line.startedAt)]
                if let title = line.title { fields["title"] = .string(title) }
                if line.state == .running { fields["elapsed"] = seconds(line.startedAt, now) }
                else if let ended = line.endedAt, line.startedAt != nil { fields["elapsed"] = seconds(line.startedAt, ended) }
                return .object(fields)
            }
        }
        var fields: [String: JSONValue] = [
            "turn": .string(turn), "conversation": .string(session), "state": .string(ended ? "ended" : "running"),
            "phase": phase.map { .string($0.rawValue) } ?? .null,
            "started_at": stamp(startedAt), "ended_at": stamp(endedAt), "elapsed": seconds(startedAt, endedAt ?? now),
            "answering": answering.map(JSONValue.string) ?? .null, "doing": doing.map(JSONValue.string) ?? .null,
            "plan": .array(lines(plan, from: 1)), "steps": .array(lines(steps, from: earlier + 1)),
            "moved_at": stamp(movedAt),
        ]
        if earlier > 0 { fields["earlier_steps"] = .int(Int64(earlier)) }
        return .object(fields)
    }

    var words: String {
        let head = (ended ? "Turn \(turn) ended" + (phase.map { " (\($0.rawValue))" } ?? "") : "Turn \(turn) is running")
            + (answering.map { "; answering: " + $0 } ?? "") + "."
        let declared = plan.isEmpty ? [] : ["Its declared plan (\(plan.count) steps, not receipts) is in result.plan."]
        let taken = steps.map { "- \($0.state.rawValue) · \($0.text) · \($0.said)" }
        let before = earlier > 0 ? ["At least \(earlier) earlier steps are counted, not listed."] : []
        return ([head] + declared + (taken.isEmpty ? ["No steps taken yet."] : ["Steps:"] + before + taken)).joined(separator: "\n")
    }
}
