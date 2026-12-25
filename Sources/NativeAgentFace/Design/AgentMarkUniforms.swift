import Foundation
// Blueprint: | `AgentMarkUniforms.swift` | `AgentMarkUniforms`: the living mark's field values for each kind of the agent's activity, and how they ease toward one another |

struct AgentMarkUniforms: Equatable, Sendable {
    var energy: Double
    var flow: Double
    var spin: Double
    var coherence: Double
    var swell: Double
    var waiting: Double
    var trouble: Double
    var hearing = 0.0

    var isStill: Bool { energy == 0 && flow == 0 && spin == 0 }

    func approaching(_ target: AgentMarkUniforms, by amount: Double, snap: Double) -> AgentMarkUniforms {
        func step(_ from: Double, _ to: Double) -> Double { from + (to - from) * amount }
        let next = AgentMarkUniforms(energy: step(energy, target.energy), flow: step(flow, target.flow),
                                     spin: step(spin, target.spin), coherence: step(coherence, target.coherence),
                                     swell: step(swell, target.swell), waiting: step(waiting, target.waiting),
                                     trouble: step(trouble, target.trouble), hearing: step(hearing, target.hearing))
        return next.distance(to: target) < snap ? target : next
    }

    func distance(to other: AgentMarkUniforms) -> Double {
        [abs(energy - other.energy), abs(flow - other.flow), abs(spin - other.spin), abs(coherence - other.coherence),
         abs(swell - other.swell), abs(waiting - other.waiting), abs(trouble - other.trouble),
         abs(hearing - other.hearing)].max() ?? 0
    }
}

extension AgentMarkUniforms {
    init(_ kind: AgentActivity.Kind) {
        switch kind {
        case .rest, .stopping:
            self.init(energy: 0, flow: 0, spin: 0, coherence: 1, swell: 1, waiting: 0, trouble: 0)
        case .hearing:
            self.init(energy: 0, flow: 0, spin: 0, coherence: 1, swell: 1.1, waiting: 0, trouble: 0, hearing: 1)
        case .thinking:
            self.init(energy: 0.55, flow: -0.7, spin: -0.05, coherence: 0.3, swell: 1, waiting: 0, trouble: 0)
        case .writing:
            self.init(energy: 0.75, flow: 0.85, spin: 0.03, coherence: 0.65, swell: 1.02, waiting: 0, trouble: 0)
        case .acting:
            self.init(energy: 0.85, flow: 0, spin: 0.32, coherence: 1, swell: 1, waiting: 0, trouble: 0)
        case .needsYou:
            self.init(energy: 0, flow: 0, spin: 0, coherence: 1, swell: 1.06, waiting: 1, trouble: 0)
        case .still:
            self.init(energy: 0, flow: 0, spin: 0, coherence: 0.7, swell: 0.94, waiting: 0, trouble: 0)
        case .trouble:
            self.init(energy: 0, flow: 0, spin: 0, coherence: 0.15, swell: 0.9, waiting: 0, trouble: 1)
        }
    }
}
