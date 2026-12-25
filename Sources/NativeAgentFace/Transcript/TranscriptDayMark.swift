import AppKit
import NativeAgentShared
// Blueprint: | `TranscriptDayMark.swift` | `TranscriptDayMark`: the day the reader is at, in words beside the scroller's thumb while the hand holds it, with the trackpad's tick as the hand crosses into another day; nothing where no day is known |

final class TranscriptDayMark: NSView {
    private let words = NSTextField(labelWithString: "")
    private var day: Date?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.67).cgColor
        words.font = .preferredFont(forTextStyle: .caption1)
        words.textColor = .white
        addSubview(words)
        setAccessibilityElement(false)
        words.setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ date: Date?, beside scroller: NSScroller) {
        guard let date, let host = scroller.superview else { return leave() }
        let now = Calendar.current.startOfDay(for: date)
        if let day, day != now { NativeAgentTick.edge.play() }
        day = now
        words.stringValue = TranscriptRenderer.dayLabel(date)
        words.sizeToFit()
        let size = NSSize(width: words.frame.width + 2 * NativeAgentSpacing.sm, height: words.frame.height + 2 * NativeAgentSpacing.xs)
        let knob = host.convert(scroller.rect(for: .knob), from: scroller), room = host.bounds
        words.setFrameOrigin(NSPoint(x: NativeAgentSpacing.sm, y: NativeAgentSpacing.xs))
        let x = knob.midX < room.midX ? knob.maxX + NativeAgentSpacing.sm : knob.minX - NativeAgentSpacing.sm - size.width
        frame = NSRect(x: max(room.minX, min(x, room.maxX - size.width)),
                       y: min(max(room.minY, knob.midY - size.height / 2), room.maxY - size.height), width: size.width, height: size.height)
        layer?.cornerRadius = size.height / 2
        guard superview !== host else { return }
        alphaValue = 0
        host.addSubview(self, positioned: .above, relativeTo: nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NativeAgentMotion.quickDuration
            animator().alphaValue = 1
        }
    }

    func leave() {
        day = nil
        removeFromSuperview()
    }
}
