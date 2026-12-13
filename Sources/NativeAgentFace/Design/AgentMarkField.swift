import Foundation
import NativeAgentShared
import SwiftUI
// Blueprint: | `AgentMarkField.swift` | `AgentMarkField`: the living mark's drawing, one light field (halo, core, orbiting motes) shaped by `AgentMarkUniforms`, a plain pulse below the field's floor, and every tunable |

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

    static let pulseCore = 0.62
    static let pulseRingAlpha = 0.55
    static let pulseRingWidth = 0.18

    static let lightMix = 0.55
    static let neutralHazes: Set<HazeColor> = [.teal, .unavailable]
    static let travelFade = 0.15
    static let contrastLine: CGFloat = 1

    struct Phases: Equatable, Sendable {
        var spin = 0.0
        var radial = 0.0
        var wander = 0.0
        var breath = 0.0

        private static let wanderPeriod = 2 * Double.pi * 10

        mutating func advance(by dt: Double, under u: AgentMarkUniforms) {
            guard dt > 0 else { return }
            spin = (spin + dt * u.spin).truncatingRemainder(dividingBy: 1)
            radial = (radial + dt * abs(u.flow) * AgentMarkField.flowRate).truncatingRemainder(dividingBy: 1)
            wander = (wander + dt * u.energy * AgentMarkField.wanderRate).truncatingRemainder(dividingBy: Self.wanderPeriod)
            breath = (breath + dt * u.energy * AgentMarkField.breathRate).truncatingRemainder(dividingBy: 1)
        }
    }

    struct Ink: Sendable {
        let haze: Color
        let hazeLight: Color
        let waiting: Color
        let trouble: Color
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

        func base(_ u: AgentMarkUniforms) -> Color {
            haze.mix(with: waiting, by: u.waiting).mix(with: trouble, by: u.trouble)
        }

        func light(_ u: AgentMarkUniforms) -> Color {
            hazeLight
                .mix(with: waiting.mix(with: .white, by: AgentMarkField.lightMix), by: u.waiting)
                .mix(with: trouble.mix(with: .white, by: AgentMarkField.lightMix), by: u.trouble)
        }
    }

    static func draw(_ u: AgentMarkUniforms, _ p: Phases, _ ink: Ink, in context: inout GraphicsContext, size: CGSize) {
        let side = min(size.width, size.height)
        guard side > 0 else { return }
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        if side < fieldFloor {
            pulse(u, p, ink, in: &context, center: center, radius: side / 2)
        } else {
            field(u, p, ink, in: &context, center: center, radius: side / 2)
        }
    }

    private static func field(_ u: AgentMarkUniforms, _ p: Phases, _ ink: Ink, in context: inout GraphicsContext,
                              center: CGPoint, radius r: CGFloat) {
        let base = ink.base(u), light = ink.light(u)
        if !ink.plain {
            glow(&context, at: center, radius: r * CGFloat(haloReach), color: base,
                 alpha: haloAlpha * (haloRestShare + (1 - haloRestShare) * u.energy))
        }
        let breath = 1 + coreBreath * u.energy * sin(2 * .pi * p.breath)
        let coreR = r * CGFloat(coreRadius * u.swell * breath)
        let inward = max(0, -u.flow)
        if ink.plain {
            context.fill(disc(center, coreR), with: .color(base))
        } else {
            let lit = CGPoint(x: center.x + coreR * coreHighlight.x, y: center.y + coreR * coreHighlight.y)
            let stops = Gradient(stops: [
                .init(color: light, location: 0),
                .init(color: base, location: CGFloat(coreLightStop + coreInwardLight * inward)),
                .init(color: base.opacity(0.9), location: 0.86),
                .init(color: base.opacity(0), location: 1),
            ])
            context.fill(disc(center, coreR), with: .radialGradient(stops, center: lit, startRadius: 0, endRadius: coreR * 1.15))
        }
        if ink.bold {
            context.stroke(disc(center, coreR), with: .color(light), lineWidth: contrastLine)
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
            let reach = moteOrbit + moteTravel * travel * (lane - 0.5) + loose * moteLoosening * sin(p.wander * 1.7 + i * 0.7)
            let point = CGPoint(x: center.x + CGFloat(cos(angle) * reach) * r, y: center.y + CGFloat(sin(angle) * reach) * r)
            let alpha = (moteRestAlpha + (1 - moteRestAlpha) * u.energy) * envelope
            let moteR = r * CGFloat(moteRadius * (0.85 + 0.3 * u.energy) * (0.6 + 0.4 * envelope))
            if ink.plain {
                context.fill(disc(point, moteR * 0.6 * CGFloat(alpha.squareRoot())), with: .color(light))
            } else {
                glow(&context, at: point, radius: moteR, color: light, alpha: alpha)
            }
        }
    }

    private static func pulse(_ u: AgentMarkUniforms, _ p: Phases, _ ink: Ink, in context: inout GraphicsContext,
                              center: CGPoint, radius r: CGFloat) {
        let base = ink.base(u)
        let coreR = r * CGFloat(pulseCore * u.swell * (1 + 1.5 * coreBreath * u.energy * sin(2 * .pi * p.breath)))
        if u.energy * sin(.pi * p.breath) > 0.02 {
            let life = p.breath
            let lane = u.flow < 0 ? 1 - life : life
            let ringR = r * CGFloat(pulseCore + (1 - pulseCore) * lane)
            let strength = u.energy * sin(.pi * life)
            let width = max(1, r * CGFloat(pulseRingWidth))
            if ink.plain {
                context.stroke(disc(center, ringR), with: .color(base), lineWidth: width * CGFloat(strength))
            } else {
                context.stroke(disc(center, ringR), with: .color(base.opacity(strength * pulseRingAlpha)), lineWidth: width)
            }
        }
        context.fill(disc(center, coreR), with: .color(base))
        if ink.bold {
            context.stroke(disc(center, coreR), with: .color(ink.light(u)), lineWidth: contrastLine)
        }
    }

    private static func glow(_ context: inout GraphicsContext, at point: CGPoint, radius: CGFloat, color: Color, alpha: Double) {
        guard radius > 0, alpha > 0 else { return }
        let gradient = Gradient(colors: [color.opacity(alpha), color.opacity(0)])
        context.fill(disc(point, radius), with: .radialGradient(gradient, center: point, startRadius: 0, endRadius: radius))
    }

    private static func disc(_ point: CGPoint, _ radius: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2))
    }
}
