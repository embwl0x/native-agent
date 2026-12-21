import AppKit
import Foundation
import NativeAgentShared

// Blueprint: | `TranscriptTextView.swift` | The one NSTextView (TextKit 2) and its scroll view: menu, pasteboard, keys, hover, folds and the soft edges |

final class TranscriptTextView: NSTextView {
    static let markdownType = NSPasteboard.PasteboardType("net.daringfireball.markdown")

    weak var controller: TranscriptDocumentController?
    private var writesMarkdownAsString = false
    private var hoverArea: NSTrackingArea?
    private var resolvedLine: NSRect?

    override func setFrameSize(_ newSize: NSSize) {
        let size = NSSize(width: newSize.width, height: controller?.viewHeight(asked: newSize.height) ?? newSize.height)
        guard size != frame.size else { return }
        super.setFrameSize(size)
        for view in subviews where controller?.attachments.hosts(view) != true && controller?.isTurnLine(view) != true
            && view.frame.size != size {
            view.setFrameSize(size)
            view.needsDisplay = true
        }
        guard size.width > 0 else { return }
        let column = min(TranscriptMetrics.column, size.width)
        let scale = window?.backingScaleFactor ?? 2
        let inset = NSSize(width: max(0, (((size.width - column) / 2) * scale).rounded(.down) / scale), height: TranscriptMetrics.documentInset)
        if textContainerInset != inset {
            textContainerInset = inset
            needsLayout = true
            controller?.placeHostedViews()
        }
        guard let container = textContainer, container.size.width != column else { return }
        let resize = { container.size = NSSize(width: column, height: CGFloat.greatestFiniteMagnitude) }
        if let controller { controller.changeContainerWidth(column, resize) } else { resize() }
    }


    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard hoverArea == nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func layout() {
        super.layout()
        resolvedLine = nil
        controller?.viewportDidLayout()
        controller?.placeHostedViews()
        controller?.placeTurnLine()
    }

    override func prepareContent(in rect: NSRect) {
        super.prepareContent(in: rect)
        resolvedLine = nil
        controller?.placeHostedViews()
    }

    override func draw(_ dirtyRect: NSRect) {
        if let resolvedLine, dirtyRect.intersects(resolvedLine) { self.resolvedLine = nil }
        super.draw(dirtyRect)
        controller?.didPaint()
    }


    private var shownHostedViews: [NSView] {
        subviews.filter { !$0.isHidden && (controller?.attachments.hosts($0) == true || controller?.hostsTurnLine($0) == true) }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        if let view = shownHostedViews.last(where: { $0.frame.contains(local) }), let hit = view.hitTest(local) { return hit }
        return super.hitTest(point)
    }

    override func accessibilityChildren() -> [Any]? {
        (super.accessibilityChildren() ?? []) + shownHostedViews
    }

    override func accessibilityHitTest(_ point: NSPoint) -> Any? {
        if let window {
            let local = convert(window.convertPoint(fromScreen: point), from: nil)
            if let view = shownHostedViews.last(where: { $0.frame.contains(local) }) { return view.accessibilityHitTest(point) }
        }
        return super.accessibilityHitTest(point)
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let resolvedLine, resolvedLine.contains(point) { return }
        resolvedLine = nil
        let onText = textIsUnder(event, at: point)
        if onText { super.mouseMoved(with: event) }
        setPointer(onText: onText, at: point)
        controller?.hover(atViewPoint: point)
        if onText { resolvedLine = plainLine(at: point) }
    }

    override func mouseExited(with event: NSEvent) {
        resolvedLine = nil
        super.mouseExited(with: event)
        setPointer(onText: false, at: .zero)
        controller?.hover(atViewPoint: nil)
    }

    override func resetCursorRects() {}

    override func cursorUpdate(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        setPointer(onText: textIsUnder(event, at: point), at: point)
    }

    private func textIsUnder(_ event: NSEvent, at point: NSPoint) -> Bool {
        lineUnder(point) != nil && textIsOnTop(event)
    }

    private var showsTextPointer = false

    private func setPointer(onText: Bool, at point: NSPoint) {
        guard onText else {
            if showsTextPointer { NSCursor.arrow.set() }
            showsTextPointer = false
            return
        }
        showsTextPointer = true
        (linkIsUnder(point) ? NSCursor.pointingHand : NSCursor.iBeam).set()
    }

    private func textIsOnTop(_ event: NSEvent) -> Bool {
        guard let root = window?.contentView?.superview ?? window?.contentView else { return false }
        let point = root.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        guard let hit = root.hitTest(point), hit.isDescendant(of: self) else { return false }
        return controller?.attachments.hosts(hit) != true
    }

    private func lineUnder(_ point: NSPoint) -> (line: NSTextLineFragment, inLine: CGPoint, rect: NSRect)? {
        let origin = textContainerOrigin
        let inContainer = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
        guard let fragment = textLayoutManager?.textLayoutFragment(for: inContainer) else { return nil }
        let frame = fragment.layoutFragmentFrame
        let inFragment = CGPoint(x: inContainer.x - frame.minX, y: inContainer.y - frame.minY)
        guard let line = fragment.textLineFragments.first(where: { $0.typographicBounds.contains(inFragment) }) else { return nil }
        let bounds = line.typographicBounds
        return (line, CGPoint(x: inFragment.x - bounds.minX, y: inFragment.y - bounds.minY),
                bounds.offsetBy(dx: frame.minX + origin.x, dy: frame.minY + origin.y))
    }

    private func plainLine(at point: NSPoint) -> NSRect? {
        guard let hit = lineUnder(point) else { return nil }
        let text = hit.line.attributedString, range = hit.line.characterRange
        guard range.length > 0, NSMaxRange(range) <= text.length else { return nil }
        var run = NSRange()
        guard text.attribute(.link, at: range.location, longestEffectiveRange: &run, in: range) == nil, run == range,
              !shownHostedViews.contains(where: { $0.frame.intersects(hit.rect) }) else { return nil }
        return hit.rect
    }

    private func linkIsUnder(_ point: NSPoint) -> Bool {
        guard let hit = lineUnder(point) else { return false }
        let line = hit.line, inLine = hit.inLine
        var index = line.characterIndex(for: inLine)
        if index > line.characterRange.location, line.locationForCharacter(at: index).x > inLine.x { index -= 1 }
        guard index >= 0, index < line.attributedString.length else { return false }
        return line.attributedString.attribute(.link, at: index, effectiveRange: nil) != nil
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 1, let controller, controller.toggleFold(atViewPoint: convert(event.locationInWindow, from: nil)) { return }
        super.mouseDown(with: event)
    }

    override func autoscroll(with event: NSEvent) -> Bool {
        guard let controller else { return super.autoscroll(with: event) }
        return controller.readerMove(onlyIfScrolled: true) { super.autoscroll(with: event) }
    }

    override func scrollRangeToVisible(_ range: NSRange) {
        guard let controller else { super.scrollRangeToVisible(range); return }
        controller.readerMove { super.scrollRangeToVisible(range) }
    }


    override func performTextFinderAction(_ sender: Any?) {
        guard let item = sender as? NSMenuItem, let action = NSTextFinder.Action(rawValue: item.tag), let controller else {
            super.performTextFinderAction(sender)
            return
        }
        controller.find(action)
    }

    func findInCompleteDocument(_ action: NSTextFinder.Action) {
        let item = NSMenuItem()
        item.tag = action.rawValue
        super.performTextFinderAction(item)
    }

    override func selectAll(_ sender: Any?) {
        guard let controller else { super.selectAll(sender); return }
        controller.withCompleteDocument { [weak self] in self?.selectCompleteDocument() }
    }

    private func selectCompleteDocument() { super.selectAll(nil) }

    override func scrollToBeginningOfDocument(_ sender: Any?) {
        guard let controller else { super.scrollToBeginningOfDocument(sender); return }
        controller.withCompleteDocument { [weak self] in self?.scrollToCompleteBeginning() }
    }

    private func scrollToCompleteBeginning() {
        guard let controller else { super.scrollToBeginningOfDocument(nil); return }
        controller.readerMove { super.scrollToBeginningOfDocument(nil) }
    }

    override func moveToBeginningOfDocument(_ sender: Any?) {
        guard let controller else { super.moveToBeginningOfDocument(sender); return }
        controller.withCompleteDocument { [weak self] in self?.moveToCompleteBeginning(selecting: false) }
    }

    override func moveToBeginningOfDocumentAndModifySelection(_ sender: Any?) {
        guard let controller else { super.moveToBeginningOfDocumentAndModifySelection(sender); return }
        controller.withCompleteDocument { [weak self] in self?.moveToCompleteBeginning(selecting: true) }
    }

    private func moveToCompleteBeginning(selecting: Bool) {
        guard let controller else { return }
        controller.readerMove {
            if selecting { super.moveToBeginningOfDocumentAndModifySelection(nil) }
            else { super.moveToBeginningOfDocument(nil) }
        }
    }

    override func copy(_ sender: Any?) {
        guard let controller, controller.hasPendingDocumentCommand else { super.copy(sender); return }
        controller.withCompleteDocument { [weak self] in self?.copyCompleteSelection() }
    }

    private func copyCompleteSelection() { super.copy(nil) }

    override func keyDown(with event: NSEvent) {
        guard let controller else { super.keyDown(with: event); return }
        controller.readerMove(onlyIfScrolled: true) { super.keyDown(with: event) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function, .shift])
        if modifiers == .command, event.window === window, controller?.isActive == true {
            switch event.charactersIgnoringModifiers {
            case "+", "=":
                TranscriptTextScale.nudge(1)
                return true
            case "-":
                TranscriptTextScale.nudge(-1)
                return true
            default:
                break
            }
        }
        guard let controller else { return super.performKeyEquivalent(with: event) }
        return controller.readerMove(onlyIfScrolled: true) { super.performKeyEquivalent(with: event) }
    }


    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        guard let controller else { return menu }
        let target = controller.menuTarget(atViewPoint: convert(event.locationInWindow, from: nil))
        var ours: [NSMenuItem] = []
        func add(_ title: String, _ symbol: String, _ action: Selector, enabled: Bool = true) {
            let item = NSMenuItem(title: title, action: enabled ? action : nil, keyEquivalent: "")
            item.target = self
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            item.representedObject = target
            ours.append(item)
        }
        if target?.codeBlockID != nil { add("Copy code", "doc.on.doc", #selector(copyCode(_:))) }
        let message = target?.message
        add("Copy message", "doc.on.doc", #selector(copyMessage(_:)), enabled: message != nil)
        add("Copy as Markdown", "doc.richtext", #selector(copyAsMarkdown(_:)), enabled: message != nil || selectedRange().length > 0)
        if let message, message.role != "user" {
            let reading = controller.isReading(message)
            add(reading ? "Stop reading" : "Read aloud", reading ? "speaker.slash" : "speaker.wave.2",
                reading ? #selector(stopReading(_:)) : #selector(readAloud(_:)))
        }
        if let message, controller.canRegenerate(message) {
            add("Regenerate response", "arrow.clockwise", #selector(regenerate(_:)))
        }
        if let message, message.role == "assistant" { add("Revise…", "pencil", #selector(revise(_:))) }
        if message != nil {
            ours.append(.separator())
            add("Remember this", "brain", #selector(rememberThis(_:)), enabled: message?.action?.canRemember == true)
            add("Show message data", "curlybraces", #selector(showMessageData(_:)))
        }
        for (offset, item) in ours.enumerated() { menu.insertItem(item, at: offset) }
        menu.insertItem(.separator(), at: ours.count)
        return menu
    }

    private func target(_ sender: Any?) -> TranscriptMenuTarget? {
        (sender as? NSMenuItem)?.representedObject as? TranscriptMenuTarget
    }

    @objc func copyCode(_ sender: Any?) {
        guard let blockID = target(sender)?.codeBlockID else { return }
        controller?.copyCode(blockID)
    }

    @objc func copyMessage(_ sender: Any?) {
        guard let id = target(sender)?.message?.id else { return }
        controller?.copyMessage(id)
    }

    @objc func copyAsMarkdown(_ sender: Any?) {
        if let controller, controller.hasPendingDocumentCommand {
            controller.withCompleteDocument { [weak self] in self?.copyAsMarkdown(sender) }
            return
        }
        if selectedRange().length > 0 {
            writesMarkdownAsString = true
            defer { writesMarkdownAsString = false }
            let copied = writeSelection(to: .general, types: [.string, Self.markdownType])
            controller?.showToast(copied ? "Copied as Markdown" : "Could not write the selection to the clipboard.")
        } else if let id = target(sender)?.message?.id {
            controller?.copyMarkdown(id)
        }
    }

    @objc func readAloud(_ sender: Any?) {
        guard let id = target(sender)?.message?.id else { return }
        controller?.readAloud(id)
    }

    @objc func stopReading(_ sender: Any?) { controller?.stopReading() }

    @objc func regenerate(_ sender: Any?) {
        guard let id = target(sender)?.message?.id else { return }
        controller?.regenerate(id)
    }

    @objc func revise(_ sender: Any?) {
        guard let id = target(sender)?.message?.id else { return }
        controller?.revise(id)
    }

    @objc func rememberThis(_ sender: Any?) {
        guard let id = target(sender)?.message?.id else { return }
        controller?.remember(id)
    }

    @objc func showMessageData(_ sender: Any?) {
        guard let id = target(sender)?.message?.id else { return }
        controller?.showData(id)
    }


    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] {
        super.writablePasteboardTypes + [Self.markdownType]
    }

    override func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == Self.markdownType || (type == .string && writesMarkdownAsString) else {
            return super.writeSelection(to: pboard, type: type)
        }
        guard let controller, let markdown = controller.text(for: selectedRanges.map(\.rangeValue), markdown: true) else { return false }
        return pboard.setString(markdown, forType: type)
    }
}

final class TranscriptMenuTarget: NSObject {
    let message: TranscriptMessageReference?
    let codeBlockID: String?

    init(message: TranscriptMessageReference?, codeBlockID: String?) {
        self.message = message
        self.codeBlockID = codeBlockID
    }
}

final class TranscriptDocumentScrollView: NSScrollView, HUDLiveResizing {
    func hudResizeEnded() {
        controller?.liveResizeEnded()
    }

    weak var controller: TranscriptDocumentController?
    private let fade = CAGradientLayer()

    override func scrollWheel(with event: NSEvent) {
        guard let controller else { super.scrollWheel(with: event); return }
        controller.readerMove(onlyIfScrolled: true) { super.scrollWheel(with: event) }
    }

    override func keyDown(with event: NSEvent) {
        guard let controller else { super.keyDown(with: event); return }
        controller.readerMove(onlyIfScrolled: true) { super.keyDown(with: event) }
    }

    override func tile() {
        super.tile()
        updateFade()
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        controller?.liveResizeEnded()
    }

    override var inLiveResize: Bool { super.inLiveResize || (window as? HUDPanel)?.isResizing == true }

    override func layout() {
        super.layout()
        updateFade()
        controller?.scrollViewDidLayout()
    }

    func updateFade() {
        if !wantsLayer { wantsLayer = true }
        guard let layer else { return }
        if layer.mask !== fade { layer.mask = fade }
        let bar = isFindBarVisible ? (findBarView?.frame.height ?? 0) : 0
        let height = max(1, bounds.height)
        let top = min(1, bar / height)
        let clearUntil = min(1, (bar + contentInsets.top) / height)
        let opaqueFrom = min(1, (bar + contentInsets.top + TranscriptMetrics.topFade) / height)
        let underComposer = contentInsets.bottom > 0
        let fadeFrom = underComposer ? min(1, max(opaqueFrom, 1 - contentInsets.bottom / height)) : 1
        let fadeTo = underComposer
            ? min(1, max(fadeFrom, 1 - max(0, contentInsets.bottom - TranscriptMetrics.bottomFade) / height)) : 1
        let locations: [NSNumber] = [0, NSNumber(value: Double(max(0, top - 0.0001))), NSNumber(value: Double(top)),
            NSNumber(value: Double(clearUntil)), NSNumber(value: Double(opaqueFrom)), NSNumber(value: Double(fadeFrom)),
            NSNumber(value: Double(fadeTo)), 1]
        let flipped = layer.contentsAreFlipped()
        let start = CGPoint(x: 0.5, y: flipped ? 0 : 1)
        let end = CGPoint(x: 0.5, y: flipped ? 1 : 0)
        guard fade.frame != layer.bounds || fade.locations != locations || fade.startPoint != start || fade.endPoint != end else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.frame = layer.bounds
        if fade.colors == nil {
            let opaque = NSColor.black.cgColor, clear = NSColor.clear.cgColor
            fade.colors = [opaque, opaque, clear, clear, opaque, opaque, clear, clear]
        }
        fade.locations = locations
        fade.startPoint = start
        fade.endPoint = end
        CATransaction.commit()
    }
}
