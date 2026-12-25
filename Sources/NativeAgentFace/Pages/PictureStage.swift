import AppKit
import NativeAgentShared
import QuartzCore
import SwiftUI
// Blueprint: | `PictureStage.swift` | `PictureStage`: the one viewer for a picture, wherever a picture is looked at (Look, a made piece): fitted whole, zoomed by pinch or a double-click where it was pressed, moved by two fingers or a drag, dragged out as its file while it is whole, an area of it held by a press and a drag (`SpotHold`), where it opens, until a click lets it go, the picture before it shown while a press is held still, a press beside it answered; another picture of the same thing put in it crosses over the one that stands at the same zoom and the same spot, and another thing's starts whole; and the place in a row with its steps (`PictureSteps`) |

struct PictureStage: NSViewRepresentable {
    let image: NSImage
    let thing: String
    let name: String
    var before: NSImage?
    var file: FileDrag.File = { nil }
    var beside: (() -> Void)?
    var touched: () -> Void = {}
    var stands: (Bool) -> Void = { _ in }
    var holding: SpotHolding?

    func makeNSView(context: Context) -> PictureScroll { PictureScroll() }

    func updateNSView(_ view: PictureScroll, context: Context) {
        view.file = file
        view.beside = beside
        view.touched = touched
        view.stands = stands
        view.before = before
        view.show(image, of: thing, called: name, holding: holding)
    }

    static func dismantleNSView(_ view: PictureScroll, coordinator: ()) { view.drag.end() }
}

final class PictureScroll: NSScrollView {
    var file: FileDrag.File = { nil }
    var beside: (() -> Void)?
    var touched: () -> Void = {}
    var stands: (Bool) -> Void = { _ in }
    var before: NSImage?
    fileprivate let drag = FileDrag()
    private let picture = PictureFlat()
    private var grip: SpotHold?
    private var pressed: NSPoint?
    private var draggedTo: NSPoint?
    private var pressedBeside = false
    private var stood: Bool?
    private var thing: String?
    private var owesSpot = false

    init() {
        super.init(frame: .zero)
        let clip = PictureClip()
        clip.drawsBackground = false
        contentView = clip
        documentView = picture
        drawsBackground = false
        hasVerticalScroller = true
        hasHorizontalScroller = true
        autohidesScrollers = true
        scrollerStyle = .overlay
        allowsMagnification = true
        minMagnification = 1
        maxMagnification = 8
        automaticallyAdjustsContentInsets = false
        let grip = SpotHold(on: self, canvas: picture)
        grip.room = { [weak picture] in picture?.bounds ?? .zero }
        grip.begins = { [weak self] in
            self?.pressed = nil
            self?.pressedBeside = false
        }
        grip.peeks = { [weak self] on in self?.picture.peek(on ? self?.before : nil) }
        self.grip = grip
        NotificationCenter.default.addObserver(self, selector: #selector(magnified), name: NSScrollView.didEndLiveMagnifyNotification, object: self)
        NotificationCenter.default.addObserver(self, selector: #selector(magnifies), name: NSScrollView.willStartLiveMagnifyNotification, object: self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var acceptsFirstResponder: Bool { false }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    private var zoomed: Bool { magnification > 1.001 }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        fit()
        if owesSpot { DispatchQueue.main.async { [weak self] in self?.comeToSpot() } }
    }

    func show(_ image: NSImage, of thing: String, called name: String, holding: SpotHolding?) {
        picture.setAccessibilityLabel(name)
        defer { grip?.take(holding) }
        let changed = thing != self.thing
        guard changed || picture.shown !== image else { return }
        let seen = !changed && zoomed ? centre : nil
        if changed {
            self.thing = thing
            owesSpot = true
            if zoomed { magnification = 1 }
        }
        picture.show(image, crosses: picture.shown != nil)
        if let seen, let fitted { lay(fitted, around: seen) } else { fit() }
        DispatchQueue.main.async { [weak self] in
            if changed { self?.tell() }
            self?.comeToSpot()
        }
    }

    private var centre: CGPoint? {
        let seen = contentView.bounds, whole = picture.frame
        return whole.isEmpty ? nil : CGPoint(x: seen.midX / whole.width, y: seen.midY / whole.height)
    }

    private var fitted: NSSize? {
        guard let size = picture.shown?.size, size.width > 0, size.height > 0, bounds.width > 0, bounds.height > 0 else { return nil }
        let scale = min(bounds.width / size.width, bounds.height / size.height)
        return NSSize(width: size.width * scale, height: size.height * scale)
    }

    private func comeToSpot() {
        guard owesSpot, bounds.width > 0, bounds.height > 0 else { return }
        owesSpot = false
        guard let grip, let spot = grip.spot, !zoomed else { return }
        let area = grip.rect(of: spot)
        magnify(toFit: picture.convert(area.insetBy(dx: -area.width * 0.3, dy: -area.height * 0.3).intersection(picture.bounds), to: contentView))
        grip.redraw()
        tell()
    }

    private func fit() {
        guard !zoomed, let fitted, picture.frame.size != fitted else { return }
        lay(fitted)
    }

    private func lay(_ size: NSSize, around centre: CGPoint? = nil) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.frame = NSRect(origin: .zero, size: size)
        var seen = contentView.bounds
        if let centre { seen.origin = NSPoint(x: centre.x * size.width - seen.width / 2, y: centre.y * size.height - seen.height / 2) }
        contentView.scroll(to: contentView.constrainBoundsRect(seen).origin)
        reflectScrolledClipView(contentView)
        CATransaction.commit()
        grip?.redraw()
    }

    private func tell() {
        guard stood != !zoomed else { return }
        stood = !zoomed
        stands(!zoomed)
    }

    @objc private func magnifies() {
        stood = false
        stands(false)
    }

    @objc private func magnified() {
        tell()
        if !zoomed { fit() }
        grip?.redraw()
    }

    override func smartMagnify(with event: NSEvent) { zoom(at: event.locationInWindow) }

    private func zoom(at place: NSPoint) {
        let goal: CGFloat
        if zoomed { goal = 1 } else {
            let shown = picture.shown?.size.width ?? 0
            goal = min(maxMagnification, max(2, shown / max(1, picture.frame.width * (window?.backingScaleFactor ?? 2))))
        }
        let point = picture.convert(place, from: nil)
        if goal > 1 { magnifies() }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NativeAgentMotion.reducesMotion ? 0 : NativeAgentMotion.standardDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().setMagnification(goal, centeredAt: point)
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated { self?.magnified() }
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit == nil || hit is NSScroller ? hit : self
    }

    private func isOnPicture(_ event: NSEvent) -> Bool { picture.bounds.contains(picture.convert(event.locationInWindow, from: nil)) }

    override func mouseDown(with event: NSEvent) {
        draggedTo = nil
        pressedBeside = !isOnPicture(event)
        pressed = pressedBeside ? nil : event.locationInWindow
        if !pressedBeside { touched() }
        if !pressedBeside, event.clickCount == 2 {
            pressed = nil
            zoom(at: event.locationInWindow)
        }
    }

    override func mouseUp(with event: NSEvent) {
        if pressedBeside, !isOnPicture(event) { beside?() }
        if let pressed, event.clickCount == 1, !dragged(event, from: pressed) { grip?.letGo() }
        (pressed, pressedBeside) = (nil, false)
        drag.end()
    }

    private func dragged(_ event: NSEvent, from start: NSPoint) -> Bool {
        draggedTo != nil || hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) > 4
    }

    override func mouseDragged(with event: NSEvent) {
        guard let pressed, dragged(event, from: pressed) else { return }
        let start = draggedTo ?? pressed
        draggedTo = event.locationInWindow
        if zoomed {
            var origin = contentView.bounds.origin
            origin.x -= (event.locationInWindow.x - start.x) / magnification
            origin.y -= (event.locationInWindow.y - start.y) / magnification
            contentView.scroll(to: contentView.constrainBoundsRect(NSRect(origin: origin, size: contentView.bounds.size)).origin)
            reflectScrolledClipView(contentView)
            return
        }
        drag.moved(event, from: self, frame: convert(picture.bounds, from: picture), picture: picture.shown, file: file)
    }
}

private final class PictureClip: NSClipView {
    override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposed)
        guard let shown = documentView?.frame else { return rect }
        if rect.width > shown.width { rect.origin.x = shown.midX - rect.width / 2 }
        if rect.height > shown.height { rect.origin.y = shown.midY - rect.height / 2 }
        return rect
    }
}

private final class PictureFlat: NSView {
    private(set) var shown: NSImage?
    private var peeked: NSImage?

    init() {
        super.init(frame: .zero)
        let face = CALayer()
        face.contentsGravity = .resize
        face.minificationFilter = .trilinear
        face.cornerRadius = ShellRadius.card
        face.cornerCurve = .continuous
        face.masksToBounds = true
        layer = face
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ image: NSImage, crosses: Bool) {
        (shown, peeked) = (image, nil)
        draw(image, over: crosses ? NativeAgentMotion.standardDuration : nil)
    }

    func peek(_ other: NSImage?) {
        guard peeked !== other, let image = other ?? shown else { return }
        peeked = other
        draw(image, over: NativeAgentMotion.quickDuration)
    }

    private func draw(_ image: NSImage, over duration: Double?) {
        if let duration {
            let cross = CATransition()
            cross.type = .fade
            cross.duration = duration
            layer?.add(cross, forKey: "cross")
        }
        layer?.contentsGravity = peeked == nil ? .resize : .resizeAspect
        layer?.contents = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }
}

struct PictureSteps: View {
    let place: Int
    let count: Int
    let step: (Int) -> Void

    var body: some View {
        HStack(spacing: NativeAgentSpacing.xs) {
            Button { step(-1) } label: { Image(systemName: "chevron.left").font(ShellType.glyph) }
                .disabled(place == 0).help("Previous").accessibilityLabel("Previous")
            Text("\(place + 1) of \(count)").monospacedDigit().foregroundStyle(ShellInk.quiet).lineLimit(1).fixedSize()
            Button { step(1) } label: { Image(systemName: "chevron.right").font(ShellType.glyph) }
                .disabled(place + 1 >= count).help("Next").accessibilityLabel("Next")
        }
        .buttonStyle(.shellGlyph)
        .font(ShellType.label)
    }
}
