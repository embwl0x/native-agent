import AppKit
import NativeAgentShared
import QuartzCore

// Blueprint: | `TranscriptFindMarks.swift` | `TranscriptFindMarks`: the found words' marks laid over the transcript's text in its own ink: soft for each match in sight, firm and rimmed for the current one, which pops as it is reached or fades in under Reduce Motion; never hit, never spoken |

final class TranscriptFindMarks: NSView {
    private let soft = CAShapeLayer()
    private let current = CAShapeLayer()

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        for mark in [soft, current] { layer?.addSublayer(mark) }
        current.lineWidth = 1
        setAccessibilityElement(false)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func mark(soft others: [CGRect], current now: [CGRect], arrives: Bool, reduceMotion: Bool) {
        let whole = now.reduce(CGRect.null) { $0.union($1) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            soft.fillColor = NSColor.labelColor.withAlphaComponent(FindMarks.softInk).cgColor
            current.fillColor = NSColor.labelColor.withAlphaComponent(FindMarks.currentInk).cgColor
            current.strokeColor = NSColor.labelColor.withAlphaComponent(FindMarks.currentRim).cgColor
        }
        soft.path = path(others, from: .zero)
        current.isHidden = now.isEmpty
        if !now.isEmpty {
            let frame = convertToLayer(whole)
            current.bounds = CGRect(origin: .zero, size: frame.size)
            current.position = CGPoint(x: frame.midX, y: frame.midY)
            current.path = path(now, from: frame.origin)
        }
        CATransaction.commit()
        if arrives, !now.isEmpty { arrive(reduceMotion: reduceMotion) }
    }

    private func path(_ rects: [CGRect], from origin: CGPoint) -> CGPath {
        let path = CGMutablePath()
        for rect in rects {
            let rect = convertToLayer(rect).offsetBy(dx: -origin.x, dy: -origin.y)
            let radius = min(ShellRadius.control / 2, rect.height / 2, rect.width / 2)
            path.addRoundedRect(in: rect, cornerWidth: radius, cornerHeight: radius)
        }
        return path
    }

    private func arrive(reduceMotion: Bool) {
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = reduceMotion ? NativeAgentMotion.standardDuration : NativeAgentMotion.quickDuration
        current.add(fade, forKey: "fade")
        guard !reduceMotion else { return }
        let pop = CASpringAnimation(perceptualDuration: NativeAgentMotion.popResponse, bounce: 1 - NativeAgentMotion.popDamping)
        pop.keyPath = "transform.scale"
        pop.fromValue = NativeAgentMotion.popScale
        pop.toValue = 1
        pop.duration = pop.settlingDuration
        current.add(pop, forKey: "pop")
    }
}
