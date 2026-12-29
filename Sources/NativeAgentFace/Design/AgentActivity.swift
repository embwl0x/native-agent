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
    init(_ kind: Kind) { self.kind = kind }

    static func turn(_ turn: TurnFace?) -> AgentActivity? {
        guard let turn, let kind = read(turn) else { return nil }
        return AgentActivity(kind)
    }

    private static func read(_ turn: TurnFace) -> Kind? {
        if turn.card?.cancellationPending == true { return .stopping }
        if turn.card?.clock.stillSince != nil { return .still }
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
