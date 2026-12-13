import Foundation
import NativeAgentShared
// Blueprint: | `AgentMarkState.swift` | `AgentMarkState`, `AgentMarkUniforms`: the one pure mapping from the face's turn and Desk values to the living mark's state and field uniforms |

enum AgentMarkState: Hashable, Sendable {
    case rest
    case thinking
    case writing
    case working
    case waitingOnYou
    case trouble

    static func of(turn: TurnFace?, deskWaiting: Bool?) -> AgentMarkState {
        live(turn) ?? (deskWaiting == true ? .waitingOnYou : .rest)
    }

    static func live(_ turn: TurnFace?) -> AgentMarkState? {
        guard let turn else { return nil }
        if turn.card?.cancellationPending == true { return .rest }
        switch turn.card?.approval?.outcome {
        case .pending?: return .waitingOnYou
        case .expired?, .unresolved?: return .trouble
        default: break
        }
        switch turn.phase {
        case .waitingOnPerson?: return .waitingOnYou
        case .failed?, .outcomeUnknown?: return .trouble
        default: break
        }
        guard turn.isRunning else { return nil }
        switch turn.phase {
        case .stalled?, .retrying?: return .trouble
        case .blocked? where turn.card?.approval == nil: return .trouble
        case .waiting?: return .rest
        case .tool?, .delegation?: return .working
        default: break
        }
        if turn.steps.contains(where: \.isRunning) { return .working }
        if turn.isThinking { return .thinking }
        if turn.isStreaming { return .writing }
        return .thinking
    }

    var uniforms: AgentMarkUniforms {
        switch self {
        case .rest:
            AgentMarkUniforms(energy: 0, flow: 0, spin: 0, coherence: 1, swell: 1, waiting: 0, trouble: 0)
        case .thinking:
            AgentMarkUniforms(energy: 0.55, flow: -0.7, spin: -0.05, coherence: 0.3, swell: 1, waiting: 0, trouble: 0)
        case .writing:
            AgentMarkUniforms(energy: 0.75, flow: 0.85, spin: 0.03, coherence: 0.65, swell: 1.02, waiting: 0, trouble: 0)
        case .working:
            AgentMarkUniforms(energy: 0.85, flow: 0, spin: 0.32, coherence: 1, swell: 1, waiting: 0, trouble: 0)
        case .waitingOnYou:
            AgentMarkUniforms(energy: 0, flow: 0, spin: 0, coherence: 1, swell: 1.06, waiting: 1, trouble: 0)
        case .trouble:
            AgentMarkUniforms(energy: 0, flow: 0, spin: 0, coherence: 0.15, swell: 0.9, waiting: 0, trouble: 1)
        }
    }
}

struct AgentMarkUniforms: Equatable, Sendable {
    var energy: Double
    var flow: Double
    var spin: Double
    var coherence: Double
    var swell: Double
    var waiting: Double
    var trouble: Double

    var isStill: Bool { energy == 0 && flow == 0 && spin == 0 }

    func approaching(_ target: AgentMarkUniforms, by amount: Double, snap: Double) -> AgentMarkUniforms {
        func step(_ from: Double, _ to: Double) -> Double { from + (to - from) * amount }
        let next = AgentMarkUniforms(energy: step(energy, target.energy), flow: step(flow, target.flow),
                                     spin: step(spin, target.spin), coherence: step(coherence, target.coherence),
                                     swell: step(swell, target.swell), waiting: step(waiting, target.waiting),
                                     trouble: step(trouble, target.trouble))
        return next.distance(to: target) < snap ? target : next
    }

    func distance(to other: AgentMarkUniforms) -> Double {
        [abs(energy - other.energy), abs(flow - other.flow), abs(spin - other.spin), abs(coherence - other.coherence),
         abs(swell - other.swell), abs(waiting - other.waiting), abs(trouble - other.trouble)].max() ?? 0
    }
}

extension AppModel {
    func agentMarkState(for session: String) -> AgentMarkState {
        let live = turnPart("agentMark", for: session, AgentMarkState.live)
        return live ?? AgentMarkState.of(turn: nil, deskWaiting: waitingOnPerson)
    }
}
