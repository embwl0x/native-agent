import Foundation
import NativeAgentShared
import SwiftUI
// Blueprint: | `AgentMarkField.swift` | `AgentMarkField`: where the living mark's light stands at one instant, one light field (halo, core, orbiting motes) shaped by `AgentMarkUniforms`, a plain pulse below the field's floor, and every tunable |

enum AgentMarkField {
    static let fieldFloor: CGFloat = 20
    static let frameInterval = 1.0 / 30
    static let maxStep = 1.0 / 15
    static let snap = 0.002
    static let wakeDuration = NativeAgentMotion.springDuration
    static let settleDuration = NativeAgentMotion.breatheDuration

    static let haloReach = 1.0
    static let haloAlpha = 0.34
    static let haloRestShare = 0.55
    static let coreRadius = 0.44
    static let coreBreath = 0.07
    static let coreLightStop = 0.5
    static let coreInwardLight = 0.22
    static let coreHighlight = CGPoint(x: -0.2, y: -0.25)
    static let coreReach = 1.15
    static let breathRate = 0.85

    static let moteCount = 3
    static let moteOrbit = 0.66
    static let moteTravel = 0.5
    static let moteRadius = 0.2
    static let moteRestAlpha = 0.42
    static let moteLoosening = 0.12
    static let flowRate = 0.45
    static let wanderRate = 1.1
    static let scatter = 0.9
    static let hearingGather = 0.12
    static let voiceLift = 0.16

    static let pulseCore = 0.62
    static let pulseRingAlpha = 0.55
    static let pulseRingWidth = 0.18

    static let lightMix = 0.55
    static let neutralHazes: Set<HazeColor> = [.teal, .unavailable]
    static let travelFade = 0.15
    static let contrastLine: CGFloat = 1

    final class Phases {
        private var last = 0.0
        var spin = 0.0
        var radial = 0.0
        var wander = 0.0
        var breath = 0.0

        private static let wanderPeriod = 2 * Double.pi * 10

        func advance(to time: Double, by elapsed: Double, under u: AgentMarkUniforms) {
            let dt = min(elapsed, time - last)
            guard dt > 0 else { return }
            last = time
            spin = (spin + dt * u.spin).truncatingRemainder(dividingBy: 1)
            radial = (radial + dt * abs(u.flow) * AgentMarkField.flowRate).truncatingRemainder(dividingBy: 1)
            wander = (wander + dt * u.energy * AgentMarkField.wanderRate).truncatingRemainder(dividingBy: Self.wanderPeriod)
            breath = (breath + dt * u.energy * AgentMarkField.breathRate).truncatingRemainder(dividingBy: 1)
        }
    }

    struct Ink: Equatable {
        private(set) var haze: Color
        private(set) var hazeLight: Color
        private(set) var waiting: Color
        private(set) var trouble: Color
        let plain: Bool
        let bold: Bool

        init(haze stored: HazeColor?, plain: Bool, bold: Bool) {
            let haze = stored ?? .unavailable
            let neutral = AgentMarkField.neutralHazes.contains(haze)
            self.haze = neutral ? NativeAgentShell.text : haze.base
            hazeLight = neutral ? NativeAgentShell.text.mix(with: .white, by: AgentMarkField.lightMix) : haze.edgeLight
            waiting = NativeAgentShell.needsYou
            trouble = NativeAgentShell.trouble
            self.plain = plain
            self.bold = bold
        }

        func resolved(in environment: EnvironmentValues) -> Ink {
            var ink = self
            ink.haze = Color(haze.resolve(in: environment))
            ink.hazeLight = Color(hazeLight.resolve(in: environment))
            ink.waiting = Color(waiting.resolve(in: environment))
            ink.trouble = Color(trouble.resolve(in: environment))
            return ink
        }

        func base(_ u: AgentMarkUniforms) -> Color {
            haze.mix(with: waiting, by: u.waiting).mix(with: trouble, by: u.trouble)
        }

        func light(_ u: AgentMarkUniforms) -> Color {
            hazeLight
                .mix(with: waiting.mix(with: .white, by: AgentMarkField.lightMix), by: u.waiting)
                .mix(with: trouble.mix(with: .white, by: AgentMarkField.lightMix), by: u.trouble)
        }
    }

    struct Spot: Equatable {
        var center: CGPoint
        var radius: CGFloat
        var alpha = 1.0
    }

    struct Pose: Equatable {
        var core: Spot
        var halo: Spot?
        var ring: Spot?
        var ringWidth: CGFloat = 0
        var motes: [Spot] = []
    }

    static func isField(_ size: CGSize) -> Bool { min(size.width, size.height) >= fieldFloor }

    static func pose(_ u: AgentMarkUniforms, _ p: Phases, plain: Bool, size: CGSize) -> Pose {
        let center = CGPoint(x: size.width / 2, y: size.height / 2), r = min(size.width, size.height) / 2
        return isField(size) ? field(u, p, plain: plain, center: center, radius: r) : pulse(u, p, plain: plain, center: center, radius: r)
    }

    private static func field(_ u: AgentMarkUniforms, _ p: Phases, plain: Bool, center: CGPoint, radius r: CGFloat) -> Pose {
        let breath = 1 + coreBreath * u.energy * sin(2 * .pi * p.breath)
        let bright = max(u.energy, u.hearing)
        var pose = Pose(core: Spot(center: center, radius: r * CGFloat(coreRadius * u.swell * breath)))
        if !plain {
            pose.halo = Spot(center: center, radius: r * CGFloat(haloReach), alpha: haloAlpha * (haloRestShare + (1 - haloRestShare) * bright))
        }
        let travel = min(abs(u.flow), 1)
        let loose = 1 - u.coherence
        for index in 0..<moteCount {
            let i = Double(index)
            let offset = i / Double(moteCount)
            let life = (p.radial + offset).truncatingRemainder(dividingBy: 1)
            let lane = u.flow >= 0 ? life : 1 - life
            let envelope = 1 - min(1, travel / travelFade) * (1 - sin(.pi * life))
            let drift = sin(p.wander * 1.3 + i * 2.399) + 0.5 * sin(p.wander * 2.1 + i * 1.1)
            let angle = 2 * .pi * (p.spin + offset) + loose * scatter * drift
            let reach = moteOrbit - hearingGather * u.hearing + moteTravel * travel * (lane - 0.5) + loose * moteLoosening * sin(p.wander * 1.7 + i * 0.7)
            let point = CGPoint(x: center.x + CGFloat(cos(angle) * reach) * r, y: center.y + CGFloat(sin(angle) * reach) * r)
            let alpha = (moteRestAlpha + (1 - moteRestAlpha) * bright) * envelope
            let radius = r * CGFloat(moteRadius * (0.85 + 0.3 * bright) * (0.6 + 0.4 * envelope))
            pose.motes.append(plain ? Spot(center: point, radius: radius * 0.6 * CGFloat(alpha.squareRoot()))
                                    : Spot(center: point, radius: radius, alpha: alpha))
        }
        return pose
    }

    private static func pulse(_ u: AgentMarkUniforms, _ p: Phases, plain: Bool, center: CGPoint, radius r: CGFloat) -> Pose {
        let core = r * CGFloat(pulseCore * u.swell * (1 + 1.5 * coreBreath * u.energy * sin(2 * .pi * p.breath)))
        var pose = Pose(core: Spot(center: center, radius: core))
        let strength = u.energy * sin(.pi * p.breath)
        guard strength > 0.02 else { return pose }
        let lane = u.flow < 0 ? 1 - p.breath : p.breath
        pose.ringWidth = max(1, r * CGFloat(pulseRingWidth)) * (plain ? CGFloat(strength) : 1)
        pose.ring = Spot(center: center, radius: r * CGFloat(pulseCore + (1 - pulseCore) * lane) + pose.ringWidth / 2,
                         alpha: plain ? 1 : strength * pulseRingAlpha)
        return pose
    }
}
