import AppKit
// Blueprint: | `TranscriptScroller.swift` | The transcript's vertical scroller: stands for the whole conversation, and gives the thumb's place to the reader while the hand has it, the day it is at said beside it (`TranscriptDayMark`); the HUD draws it as its knob in a subclass (`HUDTranscriptScroller`) |

class TranscriptScroller: NSScroller {
    weak var controller: TranscriptDocumentController?
    private(set) var inHand = false
    private var ignoresDocument = false
    private let mark = TranscriptDayMark()

    override class var isCompatibleWithOverlayScrollers: Bool { true }

    override var doubleValue: Double {
        get { super.doubleValue }
        set { if !ignoresDocument { super.doubleValue = newValue } }
    }

    override var knobProportion: CGFloat {
        get { super.knobProportion }
        set { if !ignoresDocument { super.knobProportion = newValue } }
    }

    func ignoringDocument(_ change: () -> Void) {
        ignoresDocument = true
        defer { ignoresDocument = false }
        change()
    }

    func show(value: Double, proportion: CGFloat) {
        if knobProportion != proportion { knobProportion = proportion }
        if doubleValue != value { doubleValue = value }
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        letGo()
    }

    override func trackKnob(with event: NSEvent) {
        inHand = true
        showDay()
        super.trackKnob(with: event)
        letGo()
    }

    private func letGo() {
        inHand = false
        mark.leave()
        controller?.showScroller()
    }

    override func sendAction(_ action: Selector?, to target: Any?) -> Bool {
        guard let controller, hitPart != .decrementPage, hitPart != .incrementPage else { return super.sendAction(action, to: target) }
        inHand = true
        controller.seek(to: doubleValue)
        showDay()
        return true
    }

    private func showDay() { mark.show(controller?.day(at: doubleValue), beside: self) }
}
