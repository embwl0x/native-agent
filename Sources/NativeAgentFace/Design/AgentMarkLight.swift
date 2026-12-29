import AppKit
import NativeAgentShared
import SwiftUI
// Blueprint: | `AgentMarkLight.swift` | `AgentMarkLight`: the living mark on Core Animation layers (halo, core, motes, the small mark's ring), each frame moving and fading them and drawing nothing, so the mark never holds the window for the screen, and one spring that a key kicks and the voice holds up; its frames run only while it moves, the card and its orb sharing one phase |

struct AgentMarkLight: NSViewRepresentable {
    let target: AgentMarkUniforms
    let ink: AgentMarkField.Ink
    let beat: Date?
    let voice: Double
    let moves: Bool
    let fades: Bool

    func makeNSView(context: Context) -> Light {
        let environment = context.environment
        return Light(environment.hudPane == .presence ? environment.hudFeel?.markPhases : nil)
    }
    func updateNSView(_ light: Light, context: Context) {
        light.show(target, ink.resolved(in: context.environment), beat: beat, voice: voice, moves: moves, fades: fades)
    }
    static func dismantleNSView(_ light: Light, coordinator: ()) { light.rest() }

    final class Light: NSView {
        private struct Painted: Equatable {
            let ink: AgentMarkField.Ink
            let waiting: Double
            let trouble: Double
            let inward: Double
            let field: Bool
        }

        private let halo = CAGradientLayer()
        private let core = CAGradientLayer()
        private let ring = CALayer()
        private let motes = (0..<AgentMarkField.moteCount).map { _ in CAGradientLayer() }
        private var target: AgentMarkUniforms?
        private var current: AgentMarkUniforms?
        private var ink: AgentMarkField.Ink?
        private let phases: AgentMarkField.Phases
        private var beat: Date?
        private var held = 0.0
        private var lift = 0.0
        private var speed = 0.0
        private var painted: Painted?
        private var moving = false
        private var link: CADisplayLink?
        private var last: CFTimeInterval?

        init(_ phases: AgentMarkField.Phases?) {
            self.phases = phases ?? AgentMarkField.Phases()
            super.init(frame: .zero)
            wantsLayer = true
            for gradient in [halo, core] + motes {
                gradient.type = .radial
                gradient.startPoint = CGPoint(x: 0.5, y: 0.5)
                gradient.endPoint = CGPoint(x: 1, y: 1)
                gradient.masksToBounds = true
            }
            for drawn in [halo, core, ring] + motes { layer?.addSublayer(drawn) }
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func setFrameSize(_ size: NSSize) {
            super.setFrameSize(size)
            lay()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            rest()
            if window != nil, let target, let ink, isUnsettled(target) { run(moves: moving, target, ink) }
        }

        func show(_ target: AgentMarkUniforms, _ ink: AgentMarkField.Ink, beat: Date?, voice: Double, moves: Bool, fades: Bool) {
            let struck = beat != nil && beat != self.beat && self.target != nil, held = AgentMarkField.voiceLift * voice
            self.beat = beat
            guard self.target != target || self.ink != ink || moving != moves || struck || self.held != held else { return }
            if fades, let shown = self.target, shown != target {
                let fade = CATransition()
                fade.duration = NativeAgentMotion.standardDuration
                fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
                layer?.add(fade, forKey: "fade")
            }
            (self.target, self.ink, self.held, moving) = (target, ink, held, moves)
            if struck { speed = NativeAgentMotion.hearingKick }
            run(moves: moves, target, ink)
            if struck, last == nil { advance(by: AgentMarkField.frameInterval) }
        }

        private func isUnsettled(_ target: AgentMarkUniforms) -> Bool {
            current != target || !target.isStill || abs(lift - held) > AgentMarkField.snap || abs(speed) > AgentMarkField.snap
        }

        private func run(moves: Bool, _ target: AgentMarkUniforms, _ ink: AgentMarkField.Ink) {
            if !moves || current == nil { (current, lift, speed) = (target, 0, moves ? speed : 0) }
            lay()
            guard moves, isUnsettled(target) else { return rest() }
            guard link == nil, window != nil else { return }
            let link = displayLink(target: self, selector: #selector(step(_:)))
            let rate = Float(1 / AgentMarkField.frameInterval)
            link.preferredFrameRateRange = CAFrameRateRange(minimum: rate / 2, maximum: rate, preferred: rate)
            link.add(to: .main, forMode: .common)
            self.link = link
        }

        func rest() {
            link?.invalidate()
            (link, last) = (nil, nil)
        }

        @objc private func step(_ link: CADisplayLink) {
            let dt = min(max(link.timestamp - (last ?? link.timestamp), 0), AgentMarkField.maxStep)
            last = link.timestamp
            advance(by: dt)
        }

        private func advance(by dt: Double) {
            guard moving, let target, let from = current else { return rest() }
            let duration = target.isStill && target.hearing == 0 ? AgentMarkField.settleDuration : AgentMarkField.wakeDuration
            let next = from.approaching(target, by: 1 - exp(-3 * dt / duration), snap: AgentMarkField.snap)
            current = next
            if let last { phases.advance(to: last, by: dt, under: next) }
            NativeAgentMotion.hearing.update(value: &lift, velocity: &speed, target: held, deltaTime: dt)
            if !isUnsettled(target) { (lift, speed) = (held, 0) }
            lay()
            if !isUnsettled(target) { rest() }
        }

        private func lay() {
            guard var current, let ink, bounds.width > 0, bounds.height > 0 else { return }
            current.swell *= 1 + lift
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            paint(current, ink)
            let pose = AgentMarkField.pose(current, phases, plain: ink.plain, size: bounds.size)
            place(halo, pose.halo)
            place(core, pose.core)
            place(ring, pose.ring)
            ring.borderWidth = pose.ringWidth
            for (index, mote) in motes.enumerated() { place(mote, pose.motes.indices.contains(index) ? pose.motes[index] : nil) }
            CATransaction.commit()
        }

        private func place(_ drawn: CALayer, _ spot: AgentMarkField.Spot?) {
            guard let spot, spot.radius > 0 else {
                drawn.opacity = 0
                return
            }
            drawn.bounds = CGRect(x: 0, y: 0, width: spot.radius * 2, height: spot.radius * 2)
            drawn.position = spot.center
            drawn.cornerRadius = spot.radius
            drawn.opacity = Float(spot.alpha)
        }

        private func paint(_ uniforms: AgentMarkUniforms, _ ink: AgentMarkField.Ink) {
            let now = Painted(ink: ink, waiting: uniforms.waiting, trouble: uniforms.trouble, inward: max(0, -uniforms.flow),
                              field: AgentMarkField.isField(bounds.size))
            guard painted != now else { return }
            painted = now
            let environment = EnvironmentValues()
            let base = ink.base(uniforms).resolve(in: environment).cgColor, light = ink.light(uniforms).resolve(in: environment).cgColor
            func glow(_ gradient: CAGradientLayer, _ color: CGColor) {
                gradient.colors = ink.plain ? nil : [color, color.copy(alpha: 0) ?? color]
                gradient.backgroundColor = ink.plain ? color : nil
            }
            glow(halo, base)
            for mote in motes { glow(mote, light) }
            ring.borderColor = base
            core.borderWidth = ink.bold ? AgentMarkField.contrastLine : 0
            core.borderColor = light
            let lit = now.field && !ink.plain
            core.backgroundColor = lit ? nil : base
            core.colors = lit ? [light, base, base.copy(alpha: 0.9) ?? base, base.copy(alpha: 0) ?? base] : nil
            guard lit else { return }
            core.locations = [0, AgentMarkField.coreLightStop + AgentMarkField.coreInwardLight * now.inward, 0.86, 1].map { NSNumber(value: $0) }
            core.startPoint = CGPoint(x: 0.5 + AgentMarkField.coreHighlight.x / 2, y: 0.5 + AgentMarkField.coreHighlight.y / 2)
            core.endPoint = CGPoint(x: core.startPoint.x + AgentMarkField.coreReach / 2, y: core.startPoint.y + AgentMarkField.coreReach / 2)
        }
    }
}
