import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `TurnRecord.swift` | `TurnRecord`: one turn's record as a view reads it (its steps gathered by their stable ids across every face of the turn, each with the agent's own title when it named the step, with the outcomes their receipts gave and when each was first seen finished, the newest 50 kept and at least as many earlier as it saw counted, the ids it let go bounded to as many as it keeps, what is answering, its clock from the lifecycle owner, when the record last moved), settled when the turn ends, and the one message (`Moved`) that says which of its parts moved (`turn.step`) and whether it ended |

struct TurnRecord: Sendable, Equatable {
    enum State: String, Sendable { case running, done, failed, dropped, unconfirmed }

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
    var steps: [Line] = []
    var earlier = 0
    var passed: [String] = []
    var movedAt: Date

    init(turn: String, session: String, at now: Date) {
        self.turn = turn
        self.session = session
        movedAt = now
    }

    func folded(_ face: TurnFace, doing: String?, clock: Clock?, at now: Date) -> TurnRecord {
        var next = self
        next.phase = face.phase ?? phase
        let clockEnded = clock?.ended == true || face.phase?.isTerminal == true || face.card?.isTerminal == true
        next.startedAt = clock?.startedAt ?? face.card?.clock.startedAt ?? startedAt
        next.endedAt = clock?.endedAt ?? face.card?.clock.endedAt ?? endedAt
        next.answering = face.answering
        next.doing = doing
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
        return signals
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

    func entry(at now: Date) -> TurnRecordEntry {
        let seconds = { (from: Date?, to: Date) in from.map { Int(MacChatTurnCardModel.Clock.wholeSeconds(to.timeIntervalSince($0))) } }
        let lines = steps.enumerated().map { index, line in
            TurnRecordEntry.Step(id: line.id, n: earlier + 1 + index, text: line.text, state: line.state.rawValue, said: line.said, title: line.title,
                                 startedAt: line.startedAt.map(LiveFaces.stamp),
                                 elapsed: line.state == .running ? seconds(line.startedAt, now) : line.endedAt.flatMap { seconds(line.startedAt, $0) })
        }
        return TurnRecordEntry(turn: turn, sessionID: session, state: ended ? "ended" : "running", phase: phase?.rawValue, answering: answering,
                               doing: doing, elapsed: seconds(startedAt, endedAt ?? now), steps: lines, earlierSteps: earlier > 0 ? earlier : nil,
                               startedAt: startedAt.map(LiveFaces.stamp), endedAt: endedAt.map(LiveFaces.stamp), movedAt: LiveFaces.stamp(movedAt),
                               readAt: LiveFaces.stamp(now))
    }

    var words: String {
        let head = (ended ? "Turn \(turn) ended" + (phase.map { " (\($0.rawValue))" } ?? "") : "Turn \(turn) is running")
            + (answering.map { "; answering: " + $0 } ?? "") + "."
        let taken = steps.map { "- \($0.state.rawValue) · \($0.text) · \($0.said)" }
        let before = earlier > 0 ? ["At least \(earlier) earlier steps are counted, not listed."] : []
        return ([head] + (taken.isEmpty ? ["No steps taken yet."] : ["Steps:"] + before + taken)).joined(separator: "\n")
    }
}
