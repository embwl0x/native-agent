import Foundation
import NativeAgentShared
import SwiftUI
// Blueprint: | `AgentActivity.swift` | `AgentActivity`: the one reading of what the agent is doing, from the turn's face, the user's own draft, the Desk's waiting flag and the turn clock, that the mark, the turn line, the Presence card and the glow each express; it turns still at one scheduled instant, the same everywhere |

struct AgentActivity: Equatable, Sendable {
    enum Kind: Hashable, Sendable {
        case rest
        case hearing
        case thinking
        case writing
        case acting
        case needsYou
        case still
        case trouble
        case stopping
    }

    let kind: Kind
    var stillSince: Date?
    var stallsAt: Date?

    init(_ kind: Kind, stillSince: Date? = nil, stallsAt: Date? = nil) {
        self.kind = kind
        self.stillSince = stillSince
        self.stallsAt = stallsAt
    }

    static func turn(_ turn: TurnFace?) -> AgentActivity? {
        guard let turn, let kind = read(turn) else { return nil }
        guard kind != .stopping, kind != .needsYou, kind != .rest, turn.isRunning,
              let clock = turn.card?.clock, !clock.isTerminal else { return AgentActivity(kind) }
        let since = clock.lastMovementAt
        if kind == .still { return AgentActivity(.still, stillSince: since, stallsAt: since) }
        guard clock.stepStartedAt == nil, !turn.steps.contains(where: \.isRunning) else { return AgentActivity(kind) }
        return AgentActivity(kind, stillSince: since, stallsAt: since.addingTimeInterval(TurnFace.movementNoticeAfter))
    }

    private static func read(_ turn: TurnFace) -> Kind? {
        if turn.card?.cancellationPending == true { return .stopping }
        switch turn.card?.approval?.outcome {
        case .pending?: return .needsYou
        case .expired?, .unresolved?: return .trouble
        default: break
        }
        switch turn.phase {
        case .waitingOnPerson?: return .needsYou
        case .failed?, .outcomeUnknown?: return .trouble
        default: break
        }
        guard turn.isRunning, !turn.isReplySettled else { return nil }
        return switch turn.phase {
        case .stalled?: .still
        case .retrying?: .trouble
        case .blocked? where turn.card?.approval == nil: .trouble
        case .waiting?: .rest
        case .tool?, .delegation?: .acting
        default:
            if turn.steps.contains(where: \.isRunning) { .acting }
            else if !turn.isThinking && turn.isStreaming { .writing }
            else { .thinking }
        }
    }

    func kind(at instant: Date) -> Kind {
        stalled(at: instant) ? .still : kind
    }

    func stalled(at instant: Date) -> Bool {
        stallsAt.map { instant >= $0 } ?? false
    }

    var schedule: Schedule { Schedule(stallsAt: stallsAt) }

    struct Schedule: TimelineSchedule {
        let stallsAt: Date?

        func entries(from start: Date, mode: TimelineScheduleMode) -> AnyIterator<Date> {
            let dates = stallsAt.map { $0 > start ? [start, $0] : [start] } ?? [start]
            return AnyIterator(dates.makeIterator())
        }
    }
}

extension AppModel {
    func agentActivity(for session: String) -> AgentActivity {
        turnPart("agentActivity", for: session, AgentActivity.turn)
            ?? AgentActivity(composerDraft(for: session).isHeard ? .hearing : waitingOnPerson == true ? .needsYou : .rest)
    }

    func waitsOnPerson(in session: String) -> Bool {
        turnPart("agentActivity", for: session, AgentActivity.turn).map { $0.kind == .needsYou } ?? (waitingOnPerson == true)
    }
}
