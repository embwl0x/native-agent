import AppKit
import Foundation
import NativeAgentShared

// Blueprint: | `TranscriptTextView.swift` | The one NSTextView (TextKit 2) and its scroll view: menu, pasteboard, keys (what types goes to the composer of its window, first key included, and the composer finds it back: `standing`), selecting as taking when a person's own press or key does it, settled at that press (`userSelects`), hover, folds, VoiceOver's rotors and the speaker's name at a message's first words (`TranscriptSpeakers`), the soft edges, and a column centred in the whole room, the scroll bar's lane included, so it stands over the composer and never shifts as the bar comes or goes |

final class TranscriptTextView: NSTextView {
    static let markdownType = NSPasteboard.PasteboardType("net.daringfireball.markdown")

    weak var controller: TranscriptDocumentController?
    private var writesMarkdownAsString = false
    private var hoverArea: NSTrackingArea?
    private var resolvedLine: NSRect?
    private let hostedScroll = TranscriptHostedScroll()
    private let hostedPress = TranscriptHostedPress()

    override func setFrameSize(_ newSize: NSSize) {
        let size = NSSize(width: newSize.width, height: controller?.viewHeight(asked: newSize.height) ?? newSize.height)
        guard size != frame.size else { return }
        super.setFrameSize(size)
        for view in subviews where controller?.attachments.hosts(view) != true && controller?.isTurnLine(view) != true
            && controller?.quoteButtons.contains(view) != true && controller?.edgeViews.contains(view) != true && view.frame.size != size {
            view.setFrameSize(size)
            view.needsDisplay = true
        }
        guard size.width > 0 else { return }
        let room = max(size.width, enclosingScrollView?.frame.width ?? 0)
        let column = min(TranscriptMetrics.column, room)
        let scale = window?.backingScaleFactor ?? 2
        let left = enclosingScrollView?.contentView.frame.minX ?? 0
        let inset = NSSize(width: max(0, (((room - column) / 2 - left) * scale).rounded(.down) / scale), height: TranscriptMetrics.documentInset)
        if textContainerInset != inset {
            textContainerInset = inset
            needsLayout = true
            controller?.placeHostedViews()
        }
        guard let container = textContainer, container.size.width != column else { return }
        let resize = { container.size = NSSize(width: column, height: CGFloat.greatestFiniteMagnitude) }
        if let controller { controller.together { controller.changeContainerWidth(column, resize) } }
        else { resize() }
    }


    private static let mounted = NSHashTable<TranscriptTextView>.weakObjects()

    static func standing(in window: NSWindow?, for session: String) -> TranscriptDocumentController? {
        guard let window else { return nil }
        return mounted.allObjects.first { $0.window === window && $0.controller?.sessionID == session && $0.controller?.isActive == true }?.controller
    }

    static func shows(_ session: String) -> Bool {
        mounted.allObjects.contains { $0.controller?.sessionID == session && $0.controller?.isExposed == true }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { Self.mounted.add(self) }
        hostedScroll.follow(self)
        hostedPress.follow(self)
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
        guard let controller else { return }
        controller.together {
            controller.viewportDidLayout()
            controller.placeHostedViews()
        }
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
        guard let controller else { return [] }
        let views = controller.attachments.shownViews + controller.quoteButtons + controller.edgeViews
        guard let line = controller.turnLineHost, controller.hostsTurnLine(line) else { return views }
        return views + [line]
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        if let view = shownHostedViews.last(where: { $0.frame.contains(local) }), let hit = view.hitTest(local) { return hit }
        return super.hitTest(point)
    }

    override func accessibilityChildren() -> [Any]? {
        (super.accessibilityChildren() ?? []) + shownHostedViews.sorted { $0.frame.minY < $1.frame.minY }
    }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        var actions = super.accessibilityCustomActions() ?? []
        if let controller {
            actions += controller.replyReadingActions()
            actions += controller.codeCopyActions()
            actions += controller.openWordsActions()
        }
        return actions
    }

    override func accessibilityCustomRotors() -> [NSAccessibilityCustomRotor] {
        super.accessibilityCustomRotors() + (controller?.speakers.rotors ?? [])
    }

    override func accessibilityAttributedString(for range: NSRange) -> NSAttributedString? {
        let words = super.accessibilityAttributedString(for: range)
        return words.flatMap { controller?.naming($0, in: range) } ?? words
    }

    override func accessibilityHitTest(_ point: NSPoint) -> Any? {
        let hosted: NSView? = MainActor.assumeIsolated {
            guard let window else { return nil }
            let local = convert(window.convertPoint(fromScreen: point), from: nil)
            return shownHostedViews.last { $0.frame.contains(local) }
        }
        if let hosted { return hosted.accessibilityHitTest(point) }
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
        return controller?.attachments.hosts(hit) != true && controller?.quoteButtons.contains(hit) != true && controller?.edgeViews.contains(where: { hit.isDescendant(of: $0) }) != true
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

    private func linkIsUnder(_ point: NSPoint) -> Bool { link(at: point) != nil }

    func link(at point: NSPoint) -> (value: Any, words: String, line: NSRect)? {
        guard let hit = lineUnder(point) else { return nil }
        let line = hit.line, inLine = hit.inLine
        var index = line.characterIndex(for: inLine)
        if index > line.characterRange.location, line.locationForCharacter(at: index).x > inLine.x { index -= 1 }
        guard index >= 0, index < line.attributedString.length else { return nil }
        var run = NSRange()
        guard let value = line.attributedString.attribute(.link, at: index, effectiveRange: &run) else { return nil }
        return (value, (line.attributedString.string as NSString).substring(with: run), hit.rect)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if event.clickCount == 1, let controller, controller.toggleFold(atViewPoint: point) { return }
        guard let controller else { return super.mouseDown(with: event) }
        controller.userSelects(press: true, link: linkIsUnder(point), byPerson: NativePersonInput.isPress(event)) { super.mouseDown(with: event) }
    }

    override func autoscroll(with event: NSEvent) -> Bool {
        guard let controller else { return super.autoscroll(with: event) }
        return controller.readerMove(onlyIfScrolled: true) { super.autoscroll(with: event) }
    }

    override func scrollRangeToVisible(_ range: NSRange) {
        guard let controller else { super.scrollRangeToVisible(range); return }
        controller.readerMove { super.scrollRangeToVisible(range) }
    }


    override func selectAll(_ sender: Any?) {
        guard let controller else { super.selectAll(sender); return }
        let byPerson = NativePersonInput.isPressing
        controller.selectWhole(moves: false) { [weak self] in self?.selectCompleteDocument(byPerson: byPerson) == true }
    }

    private func selectCompleteDocument(byPerson: Bool) -> Bool {
        guard let controller, controller.reaches(controller.holdAll(), or: "The whole conversation couldn’t be selected") else { return false }
        controller.userSelects(byPerson: byPerson) { super.selectAll(nil) }
        return selectedRange().length > 0
    }

    override func scrollToBeginningOfDocument(_ sender: Any?) {
        guard let controller else { super.scrollToBeginningOfDocument(sender); return }
        controller.withStart { [weak self] in self?.scrollToCompleteBeginning() }
    }

    private func scrollToCompleteBeginning() {
        guard let controller else { super.scrollToBeginningOfDocument(nil); return }
        guard controller.reaches(controller.holdStart(), or: "The first message couldn’t be shown") else { return }
        controller.readerMove { super.scrollToBeginningOfDocument(nil) }
    }

    override func scrollToEndOfDocument(_ sender: Any?) {
        guard let controller else { super.scrollToEndOfDocument(sender); return }
        controller.goToLatest()
    }

    override func moveToEndOfDocument(_ sender: Any?) {
        controller?.cancelSelection()
        controller?.chooseDestination()
        guard controller.map({ $0.reaches($0.holdLatest(), or: "The newest message couldn’t be shown") }) != false else { return }
        super.moveToEndOfDocument(sender)
    }

    override func moveToEndOfDocumentAndModifySelection(_ sender: Any?) {
        guard let controller else { super.moveToEndOfDocumentAndModifySelection(sender); return }
        let byPerson = NativePersonInput.isPressing
        controller.selectWhole(moves: true) { [weak self] in self?.selectToCompleteEnd(byPerson: byPerson) == true }
    }

    private func selectToCompleteEnd(byPerson: Bool) -> Bool {
        guard let controller, controller.reaches(controller.holdAll(), or: "The selection couldn’t reach the newest message") else { return false }
        controller.userSelects(byPerson: byPerson) { controller.readerMove { super.moveToEndOfDocumentAndModifySelection(nil) } }
        return selectedRange().length > 0
    }

    override func moveToBeginningOfDocument(_ sender: Any?) {
        guard let controller else { super.moveToBeginningOfDocument(sender); return }
        let byPerson = NativePersonInput.isPressing
        controller.cancelSelection()
        controller.withStart(caret: true) { [weak self] in _ = self?.moveToCompleteBeginning(selecting: false, byPerson: byPerson) }
    }

    override func moveToBeginningOfDocumentAndModifySelection(_ sender: Any?) {
        guard let controller else { super.moveToBeginningOfDocumentAndModifySelection(sender); return }
        let byPerson = NativePersonInput.isPressing
        controller.selectWhole(moves: true) { [weak self] in self?.moveToCompleteBeginning(selecting: true, byPerson: byPerson) == true }
    }

    private func moveToCompleteBeginning(selecting: Bool, byPerson: Bool) -> Bool {
        guard let controller else { return false }
        guard selecting ? controller.reaches(controller.holdAll(), or: "The selection couldn’t reach the first message")
                : controller.reaches(controller.holdStart(), or: "The first message couldn’t be shown") else { return false }
        controller.userSelects(byPerson: byPerson) {
            controller.readerMove {
                if selecting { super.moveToBeginningOfDocumentAndModifySelection(nil) }
                else { super.moveToBeginningOfDocument(nil) }
            }
        }
        return selectedRange().length > 0
    }

    override func copy(_ sender: Any?) {
        guard let controller, controller.model.history.selection != nil else {
            controller?.model.history.openingCopy = nil
            super.copy(sender)
            return
        }
        controller.model.history.selection?.copy = { [weak self] in self?.copyCompleteSelection() }
    }

    private func copyCompleteSelection() { super.copy(nil) }

    override func keyDown(with event: NSEvent) {
        guard let controller else { super.keyDown(with: event); return }
        if Self.types(event), let composer = controller.composer { return composer.come(with: event) }
        let before = selectedRange()
        controller.userSelects(byPerson: NativePersonInput.isPress(event)) { controller.readerMove(onlyIfScrolled: true) { super.keyDown(with: event) } }
        if selectedRange() != before, selectedRange().length == 0 { controller.enteredReply(at: selectedRange().location) }
    }

    private static func types(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.isDisjoint(with: [.command, .control]), ![36, 48, 49, 51, 53, 76].contains(event.keyCode) else { return false }
        guard let first = event.characters?.unicodeScalars.first?.value else { return true }
        return first >= 0x20 && first != 0x7F && !(0xF700...0xF8FF).contains(first)
    }

    override func setAccessibilitySelectedTextRange(_ range: NSRange) {
        guard let controller else { return super.setAccessibilitySelectedTextRange(range) }
        controller.userSelects(byPerson: false) { super.setAccessibilitySelectedTextRange(range) }
        if range.location != NSNotFound, selectedRange() == range { controller.enteredReply(at: range.location) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        if modifiers == .command, event.charactersIgnoringModifiers == "=", event.window === window, controller?.isActive == true {
            TranscriptTextScale.nudge(1)
            return true
        }
        guard let controller else { return super.performKeyEquivalent(with: event) }
        return controller.readerMove(onlyIfScrolled: true) { super.performKeyEquivalent(with: event) }
    }


    override func menu(for event: NSEvent) -> NSMenu? {
        guard let controller else { return super.menu(for: event) }
        let chosen = selectedRange()
        let selection = selectedRanges.map(\.rangeValue).filter { $0.length > 0 }
        var native: NSMenu?
        controller.userSelects(byPerson: NativePersonInput.isPress(event)) { native = super.menu(for: event) }
        let menu = native ?? NSMenu()
        let holds = chosen.length > 0 && selectedRange() == chosen && controller.hand != nil
        let target = controller.menuTarget(atViewPoint: convert(event.locationInWindow, from: nil))
        var ours: [NSMenuItem] = []
        func add(_ title: String, _ symbol: String, _ action: Selector, enabled: Bool = true) {
            let item = NSMenuItem(title: title, action: enabled ? action : nil, keyEquivalent: "")
            item.target = self
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            item.representedObject = target
            ours.append(item)
        }
        if holds { add("Ask about this", "text.bubble", #selector(askAboutSelection(_:))) }
        else if target?.thing != nil { add("Ask about this", "text.bubble", #selector(askAbout(_:))) }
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
            if let message, message.role == "assistant", !selection.isEmpty {
                target?.selectedWords = controller.selectedWords(selection, in: message.id)
            }
            add("Remember this", "brain", #selector(rememberThis(_:)),
                enabled: message?.role == "assistant" && (selection.isEmpty || target?.selectedWords != nil))
            add("Show message data", "curlybraces", #selector(showMessageData(_:)))
        }
        for (offset, item) in ours.enumerated() { menu.insertItem(item, at: offset) }
        menu.insertItem(.separator(), at: ours.count)
        return menu
    }

    private func target(_ sender: Any?) -> TranscriptMenuTarget? {
        (sender as? NSMenuItem)?.representedObject as? TranscriptMenuTarget
    }

    @objc func askAboutSelection(_ sender: Any?) { controller?.askAboutSelection() }

    @objc func askAbout(_ sender: Any?) {
        guard let thing = target(sender)?.thing else { return }
        controller?.askAbout(thing)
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
        if let controller, controller.model.history.selection != nil {
            controller.model.history.selection?.copy = { [weak self] in self?.copyAsMarkdown(sender) }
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

    @objc func stopReading(_ sender: Any?) {
        guard let id = target(sender)?.message?.id else { return }
        controller?.stopReading(id)
    }

    @objc func regenerate(_ sender: Any?) {
        guard let id = target(sender)?.message?.id else { return }
        controller?.regenerate(id)
    }

    @objc func revise(_ sender: Any?) {
        guard let id = target(sender)?.message?.id else { return }
        controller?.revise(id)
    }

    @objc func rememberThis(_ sender: Any?) {
        guard let target = target(sender), let message = target.message, message.session == controller?.sessionID else { return }
        controller?.remember(message.id, selection: target.selectedWords)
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
    let thing: InHand?
    var selectedWords: String?

    init(message: TranscriptMessageReference?, codeBlockID: String?, thing: InHand?) {
        self.message = message
        self.codeBlockID = codeBlockID
        self.thing = thing
    }
}

final class TranscriptDocumentScrollView: NSScrollView, HUDSized {
    func hudSized() {
        controller?.liveResizeEnded()
    }

    weak var controller: TranscriptDocumentController?
    private let fade = CAGradientLayer()

    override func reflectScrolledClipView(_ clip: NSClipView) {
        guard let controller, let scroller = verticalScroller as? TranscriptScroller else { super.reflectScrolledClipView(clip); return }
        scroller.ignoringDocument { super.reflectScrolledClipView(clip) }
        controller.showScroller()
    }

    override func scrollWheel(with event: NSEvent) {
        guard let controller else { super.scrollWheel(with: event); return }
        controller.chooseDestination()
        controller.readerMove(onlyIfScrolled: true) { super.scrollWheel(with: event) }
    }

    override func magnify(with event: NSEvent) {
        if controller?.pinch(event) != true { super.magnify(with: event) }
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

    override var inLiveResize: Bool { super.inLiveResize || (window as? HUDPanel)?.isSizing == true }

    override func layout() {
        super.layout()
        updateFade()
        controller?.scrollViewDidLayout()
    }

    func updateFade() {
        if !wantsLayer { wantsLayer = true }
        guard let layer else { return }
        if layer.mask !== fade { layer.mask = fade }
        let height = max(1, bounds.height)
        let top = contentInsets.top
        let clearUntil = min(1, top / height)
        let opaqueFrom = min(1, (top + TranscriptMetrics.topFade) / height)
        let underComposer = contentInsets.bottom > 0
        let fadeFrom = underComposer ? min(1, max(opaqueFrom, 1 - contentInsets.bottom / height)) : 1
        let fadeTo = underComposer
            ? min(1, max(fadeFrom, 1 - max(0, contentInsets.bottom - TranscriptMetrics.bottomFade) / height)) : 1
        let locations: [NSNumber] = [0, NSNumber(value: Double(clearUntil)), NSNumber(value: Double(opaqueFrom)),
            NSNumber(value: Double(fadeFrom)), NSNumber(value: Double(fadeTo)), 1]
        let flipped = layer.contentsAreFlipped()
        let start = CGPoint(x: 0.5, y: flipped ? 0 : 1)
        let end = CGPoint(x: 0.5, y: flipped ? 1 : 0)
        guard fade.frame != layer.bounds || fade.locations != locations || fade.startPoint != start || fade.endPoint != end else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.frame = layer.bounds
        if fade.colors == nil {
            let opaque = NSColor.black.cgColor, clear = NSColor.clear.cgColor
            fade.colors = [clear, clear, opaque, opaque, clear, clear]
        }
        fade.locations = locations
        fade.startPoint = start
        fade.endPoint = end
        CATransaction.commit()
    }
}
