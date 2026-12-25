import CoreFoundation
import CoreGraphics
import ObjectiveC
import QuartzCore
import AppKit
import OSLog
import Foundation
import Observation
import NativeAgentShared
import SwiftUI
// Blueprint: | `TranscriptDocumentController.swift` | Mac transcript geometry, layout as one owner spending one slice a display frame, or while its window is not drawn (`isDrawn`) laid at once with the rest a slice a turn of the main actor, so it is never behind, painting, when its opening page stands (painted, or known not to be drawn), when its conversation comes on the screen and leaves it, how long its first paint took, a reader that stands while its window is on screen, or for as long as the HUD's chat does, and each conversation's reading place |

@MainActor
final class TranscriptDocumentController: TranscriptReaderCore {
    let scrollView = TranscriptDocumentScrollView()
    let textView: TranscriptTextView
    let attachments = TranscriptAttachments()
    private(set) lazy var speakers = TranscriptSpeakers(self)
    let model: TranscriptDocumentModel
    private(set) weak var handle: TranscriptDocumentHandle?
    private(set) var appModel: AppModel?
    private(set) var environment: EnvironmentValues?
    var turnLineHost: TranscriptTurnLineHost?
    let turnLineBox = TranscriptTurnLineBox()
    var turnLineReport = TranscriptTurnLine.Report()
    var turnLineHeight: CGFloat = 0
    var turnLineShown = false
    var turnLineEase: (from: CGFloat, to: CGFloat, alpha: CGFloat, start: CFTimeInterval)?
    var turnLineLink: CADisplayLink?
    var turnLineRide: ClosedRange<CGFloat>?
    private(set) var floatingLift: CGFloat = 0

    private(set) var sessionID = ""
    private(set) var presentation = ""
    var held: HeldConversation?
    var thingsFrom: (rows: Int, live: [FaceResolvedAttachment]?, face: TranscriptRowFace?, issue: String?)?
    var heldChanges: Task<Void, Never>?
    var print: HeldPrint?
    var lastGeometry: TranscriptReaderGeometry?
    private var opening: (at: ContinuousClock.Instant, held: Bool)?
    var speechChanges: Task<Void, Never>?
    var data = TranscriptAttachmentData(sessionID: "")

    private(set) var containerWidth = TranscriptMetrics.column
    private var fitter: (width: CGFloat, scale: CGFloat, renderer: TranscriptRenderer)?
    private var scaleObserver: NotificationCenter.ObservationToken?
    private var displayOptionsObserver: NotificationCenter.ObservationToken?
    private(set) var scale = TranscriptTextScale.scale
    private(set) var quiet = false
    private var reduceMotion = false
    private(set) var pageVisible = true
    private var pageLeft = false
    private var heldHeight: CGFloat?
    private var layoutLink: CADisplayLink?
    private var layoutTurns: Task<Void, Never>?
    var unreadRow: Int?
    private var voiceOver: NSKeyValueObservation?
    private(set) var historyHeightOwed = false
    private(set) var liveScrolling = false
    private(set) var completeDocument = false
    private(set) var pageRows: Int?
    var openingActions: [@MainActor () -> Void] = []
    var startActions: [@MainActor () -> Void] = []
    var completeActions: [@MainActor () -> Void] = []
    var sighted: ReplySight?
    var enteredLiveTurn: String?
    var openedLine: NSRange?
    var enteredMessage: String?
    var sightTold: Task<Void, Never>?
    var bodyLife: UUID?
    var pendingReveal: TranscriptReveal?
    var pendingPlace: TranscriptPlace?
    var seeksUnread = false
    let positionLog = Logger(subsystem: "NativeAgent", category: "TranscriptPosition")
    private var widthRestylePending = false
    private var widthRestyleOwed = false
    var hoverReach: ClosedRange<CGFloat>?
    var finding = Finding()
    var holding = Holding()
    var sentDrawing: SentDrawing?
    var sentChips: [String: FaceAttachment] = [:]
    var sentHeld: [String: SentMessageHold] = [:]

    init(model: TranscriptDocumentModel) {
        self.model = model
        let storage = NSTextStorage()
        let content = NSTextContentStorage()
        content.textStorage = storage
        let layout = NSTextLayoutManager()
        content.addTextLayoutManager(layout)
        let container = NSTextContainer()
        layout.textContainer = container
        let text = TranscriptTextView(frame: .zero, textContainer: container)
        textView = text
        super.init(content: content, layout: layout, storage: storage,
                   folds: TranscriptLayoutDelegate(user: TranscriptUserFragment.init(textElement:range:),
                                                   code: TranscriptCodeFragment.init(textElement:range:)),
                   rules: TranscriptReaderRules(maxLagBytes: ChatStreamPacer.maxLagBytes,
                                                foldFollowsEnd: true, copySkipsEmptyParagraphs: false, reach: 80))
        model.controller = self
        configureViews()
        attachments.sizesChanged = { [weak self] in self?.relayoutAttachments($0, relaid: $1) }
        attachments.retryMessage = { [weak self] message in self?.regenerate(message) }
        attachments.resolveSent = { [weak self] message, act in self?.appModel?.resolveSent(message, by: act) }
        attachments.askAbout = { [weak self] held, block, face in self?.askAbout(held, in: block, on: face) }
        attachments.look = { [weak self] in self?.appModel?.tableLooks[$0] ?? TableLook() }
        attachments.takeBack = { [weak self] in self?.takeBack($0) }
        attachments.tellReader = { [weak self] words in self?.showToast(words) }
        attachments.find = { [weak self] in self?.handle?.find }
        attachments.foundLanded = { [weak self] in self?.foundLanded($0, $1, $2) }
        attachments.rowLanded = { [weak self] in self?.rowLanded($0, $1, $2) }
        attachments.isAway = { [weak self] in self?.isAway($0) ?? false }
        attachments.readingTop = { [weak self] in self?.readingTop ?? 0 }
        attachments.growthBegins = { [weak self] in self?.growthBegins() ?? false }
        attachments.readStep = { [weak self] message in try await self?.stepThings(message) ?? [] }
        attachments.readOpen = { [weak self] id in try await self?.openThings(id) ?? [] }
    }

    private func configureViews() {
        textView.controller = self
        textView.delegate = self
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.importsGraphics = false
        textView.allowsUndo = false
        textView.drawsBackground = false
        textView.backgroundColor = .clear
        textView.isAutomaticLinkDetectionEnabled = false
        textView.linkTextAttributes = [.cursor: NSCursor.pointingHand]
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        if let container = textView.textContainer {
            container.widthTracksTextView = false
            container.heightTracksTextView = false
            container.lineFragmentPadding = 0
            container.size = NSSize(width: TranscriptMetrics.column, height: CGFloat.greatestFiniteMagnitude)
        }
        content.delegate = folds
        layout.delegate = folds

        scrollView.userInterfaceLayoutDirection = TranscriptDirection.rightToLeft ? .rightToLeft : .leftToRight
        scrollView.controller = self
        scrollView.contentView = TranscriptClipView()
        let scroller = TranscriptScroller(frame: NSRect(x: 0, y: 0, width: 16, height: 100))
        scroller.controller = self
        scrollView.verticalScroller = scroller
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.contentView.drawsBackground = false
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        scrollView.documentView = textView
        textView.frame = NSRect(x: 0, y: 0, width: scrollView.contentSize.width, height: 0)

        let center = NotificationCenter.default
        clip.postsBoundsChangedNotifications = true
        clip.postsFrameChangedNotifications = true
        center.addObserver(self, selector: #selector(clipMoved(_:)), name: NSView.boundsDidChangeNotification, object: clip)
        center.addObserver(self, selector: #selector(clipMoved(_:)), name: NSView.frameDidChangeNotification, object: clip)
        center.addObserver(self, selector: #selector(liveScrollStarted(_:)), name: NSScrollView.willStartLiveScrollNotification, object: scrollView)
        center.addObserver(self, selector: #selector(liveScrollMoved(_:)), name: NSScrollView.didLiveScrollNotification, object: scrollView)
        center.addObserver(self, selector: #selector(liveScrollEnded(_:)), name: NSScrollView.didEndLiveScrollNotification, object: scrollView)
        center.addObserver(self, selector: #selector(windowShown(_:)), name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        scaleObserver = center.addObserver(of: nil, for: TranscriptTextScale.Changed.self) { [weak self] _ in
            self?.scaleChanged()
        }
        let workspace = NSWorkspace.shared
        displayOptionsObserver = workspace.notificationCenter.addObserver(
            of: nil, for: NSWorkspace.AccessibilityDisplayOptionsDidChangeMessage.self
        ) { [weak self] _ in
            self?.scaleChanged()
        }
        voiceOver = workspace.observe(\.isVoiceOverEnabled) { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.voiceOverChanged() }
        }
    }

    private func voiceOverChanged() {
        if sighted != nil { report(sight: isDrawn ? sighted : nil) }
        enteredMessage = nil
        if holdsConversation, !holdAll() { showToast("VoiceOver can’t reach the whole conversation: part of it couldn’t be drawn.") }
        continueDocumentLayout()
    }

    deinit {
        heldChanges?.cancel()
        speechChanges?.cancel()
        holding.changes?.cancel()
    }

    func dismantle() {
        keepPlace()
        stopLink()
        stopLayout()
        stopGrowth()
        speechChanges?.cancel()
        speechChanges = nil
        holding.changes?.cancel()
        releaseReader()
        if handle?.controller === self { handle?.find.end() }
        scaleObserver = nil
        displayOptionsObserver = nil
        voiceOver = nil
        NotificationCenter.default.removeObserver(self)
        if handle?.controller === self { handle?.controller = nil }
        model.controller = nil
        pendingOpen = true
        clearDocument()
    }

    var isActive: Bool { pageVisible && !quiet }
    var isDrawn: Bool {
        pageVisible && textView.window.map { $0.isVisible && $0.occlusionState.contains(.visible) } == true
    }

    func update(
        sessionID: String, presentation: String, topInset: CGFloat, bottomInset: CGFloat, floatingLift: CGFloat, pageVisible: Bool,
        pageLeft: Bool, environment: EnvironmentValues, appModel: AppModel, handle: TranscriptDocumentHandle?, sent: [SentMessage]
    ) {
        self.appModel = appModel
        self.environment = environment
        quiet = environment.quietOffscreenRead
        let captured = quiet ? environment.quietCaptureSession?.printed : nil
        guard !quiet || captured != nil else {
            model.pressIssue = "The offscreen transcript has no prepared page."
            return
        }
        reduceMotion = environment.accessibilityReduceMotion
        let turned = self.pageVisible != pageVisible
        self.pageVisible = pageVisible
        self.pageLeft = pageLeft
        if let scroll = textView.enclosingScrollView {
            if !pageLeft {
                scroll.alphaValue = 1
                scroll.isHidden = false
            } else if !scroll.isHidden {
                scroll.alphaValue = 0
                Task { @MainActor [weak self] in
                    guard let self, self.pageLeft else { return }
                    self.textView.enclosingScrollView?.isHidden = true
                }
            }
        }
        if self.handle !== handle {
            if self.handle?.controller === self {
                self.handle?.find.end()
                self.handle?.controller = nil
            }
            self.handle = handle
            handle?.controller = self
        }
        if sessionID != self.sessionID || presentation != self.presentation || captured.map({ $0.reader != readerID }) == true {
            self.presentation = presentation
            resetSession(sessionID, captured: captured)
            if handle?.pendingReveal?.session != sessionID { handle?.pendingReveal = nil }
        }
        if let asked = handle?.pendingReveal, asked.session == sessionID {
            handle?.pendingReveal = nil
            reveal(asked)
        }
        attachments.updateEnvironment(environment)
        mountTurnLine(environment: environment)

        let lifted = self.floatingLift != floatingLift
        self.floatingLift = floatingLift
        setInsets(top: topInset, bottom: bottomInset)
        if lifted {
            placeTurnLine()
            noteSight()
        }
        submitReader()
        drawSent(sent)
        if pendingOpen { open() }
        revealIfAsked()
        if turned { sightTurned() }
    }

    func stands(_ window: NSWindow) -> Bool { window.isVisible || window is HUDPanel }

    @objc private func windowShown(_ note: Notification) {
        guard let window = note.object as? NSWindow, window === textView.window else { return }
        updateTurnLineActivity()
        guard !quiet else { return }
        if stands(window) {
            submitReader()
            sightTurned()
        } else if print != nil {
            resetSession(sessionID, captured: nil)
        }
    }

    private func sightTurned() {
        if !isDrawn {
            finishReveal()
            finishGrowth()
            stepTurnLine(nil)
            stopLayout()
            releaseOpening()
            if sighted != nil { report(sight: nil) }
        } else {
            noteSight()
            if pendingReveal?.readAnswer == true { revealIfAsked() }
        }
        continueDocumentLayout()
    }

    private func releaseOpening() {
        guard openingHeld, !isDrawn, !pendingOpen, !shown.blocks.isEmpty else { return }
        openingStands()
    }

    private func resetSession(_ id: String, captured: (reader: UUID, page: TranscriptPressStep)?) {
        keepPlace()
        if id != sessionID { endConversation(startingWith: id) }
        releaseReader()
        if handle?.controller === self {
            handle?.find.end()
            handle?.above.forget()
        }
        readerID = captured?.reader ?? UUID()
        sessionID = id
        pendingOpen = true
        seeksUnread = false
        following = true
        heldHeight = nil
        layoutOffset = nil
        historyHeightOwed = false
        liveScrolling = false
        grown = false
        forgetTurnLine()
        completeDocument = false
        pageRows = nil
        cancelHistoryCommands()
        held = id.isEmpty ? nil : appModel?.picture.conversation(id)
        if keepsPlace, let handle, handle.places[id] == nil, let place = held?.takePlace() { handle.places[id] = place }
        pendingPlace = quiet ? nil : handle?.places[id]
        opening = quiet ? nil : (ContinuousClock.now, held?.isHeld == true)
        sighted = nil
        enteredLiveTurn = nil
        enteredMessage = nil
        openedLine = nil
        clearDocument()
        model.pressIssue = nil
        model.conversationIssue = nil
        data = if quiet, let held { TranscriptAttachmentData(held) } else { TranscriptAttachmentData(sessionID: id) }
        sentDrawing = nil
        sentChips = [:]
        sentHeld = [:]
        model.waitingForScript = held?.isHeld != true
        lastGeometry = nil
        thingsFrom = nil
        observeHand()
        if let captured { receive(captured.page) }
        setHover(nil, code: nil)
    }

    func keepPlace() {
        guard !quiet, let handle, !sessionID.isEmpty, !pendingOpen, !shown.blocks.isEmpty, pendingPlace == nil else { return }
        guard clip.bounds.height > 0 else { return }
        let distance = maxOriginY - clip.bounds.minY
        if holdsEnd, distance <= 1 {
            handle.places[sessionID] = nil
        } else {
            moving { layout.textViewportLayoutController.layoutViewport() }
            if let place = topPlace() { handle.places[sessionID] = place }
        }
        if keepsPlace { held?.place = handle.places[sessionID] }
        positionLog.debug("save distance=\(distance) block=\(handle.places[self.sessionID]?.line.block ?? -1)")
    }

    var replyWidth: CGFloat { containerWidth - 2 * TranscriptMetrics.gutter }

    override var isCurrentReader: Bool { model.controller === self }
    override var isSeen: Bool { !textView.visibleRect.isEmpty }
    override var holdsConversation: Bool { NSWorkspace.shared.isVoiceOverEnabled }
    override var keepsHeld: Bool { holdsConversation || textView.selectedRange().length > 0 }
    override var sought: Sought? {
        if let asked = pendingReveal { return block(of: asked).map { .paragraph($0) } ?? .message(asked.message) }
        return pendingPlace.map { .paragraph($0.line.id) }
    }

    override func letGoSelection() { textView.setSelectedRange(NSRange(location: textView.selectedRange().location, length: 0)) }

    var clip: NSClipView { scrollView.contentView }
    override var readingTop: CGFloat { clip.bounds.minY + restingTop }
    var readingBottom: CGFloat { clip.bounds.maxY - scrollView.contentInsets.bottom }
    private var maxOriginY: CGFloat {
        max(-restingTop, textView.frame.height + scrollView.contentInsets.bottom - clip.bounds.height)
    }
    override var reachesEnd: Bool? {
        guard holdsEnd else { return false }
        guard let last = lastFragmentFrame(ensuringLayout: true) else { return shown.blocks.isEmpty ? true : nil }
        return documentEnd(last) - readingBottom <= 1 || textView.frame.height - readingBottom <= 1
    }

    func scroll(toOriginY y: CGFloat) {
        let clamped = min(max(y, -scrollView.contentInsets.top), maxOriginY)
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: clamped))
        scrollView.reflectScrolledClipView(clip)
    }

    func readerMove<Result>(onlyIfScrolled: Bool = false, toward row: Int? = nil, _ change: () -> Result) -> Result {
        guard !selfMoving else { return change() }
        let origin = clip.bounds.origin
        return moving {
            let result = change()
            if !pendingOpen, !onlyIfScrolled || clip.bounds.origin != origin { readerDidMove(toward: row) }
            return result
        }
    }

    private func readerDidMove(toward row: Int?) {
        seeksUnread = false
        readerTookOver()
        answer = nil
        pendingPlace = nil
        unreadRow = row
        releaseLayoutPlace()
        guard let reached = reachesEnd else { didMove(); return }
        following = reached
        if following, !liveScrolling { landAtEnd() }
        if !following { fillNear() }
        didMove()
    }

    private func documentEnd(_ last: CGRect) -> CGFloat {
        last.maxY + textView.textContainerOrigin.y + (holdsEnd ? turnLineHeight : 0) + textView.textContainerInset.height
    }

    private func measuredEnd() -> CGFloat? {
        let reach = (readingBottom - readingTop) / 2
        var covered: CGFloat = 0
        var top: CGFloat?
        _ = layout.enumerateTextLayoutFragments(from: content.documentRange.endLocation, options: [.reverse, .ensuresLayout]) { fragment in
            top = fragment.layoutFragmentFrame.minY
            covered += fragment.layoutFragmentFrame.height
            return covered < reach
        }
        return top.map { ceil(documentEnd(CGRect(x: 0, y: $0, width: 0, height: covered))) }
    }

    override func layOutDocument(fromBlock block: Int) {
        guard let start = block == 0 && storage.length > 0 ? 0 : starts().indices.contains(block) ? start(block) : starts().last else { return }
        if pendingPlace != nil || (block == 0 && !pendingOpen && !following) { historyHeightOwed = true }
        layoutOffset = min(layoutOffset ?? start, start)
    }

    override func continueDocumentLayout() {
        guard layoutLink == nil, layoutTurns == nil, !scrollView.inLiveResize,
              layoutOffset != nil || historyHeightOwed || owesSlide else { return }
        guard isDrawn else {
            layoutTurns = Task { [weak self] in
                while let self, !Task.isCancelled, !self.isDrawn, self.layoutStep() { await Task.yield() }
                guard let self, !Task.isCancelled else { return }
                self.layoutTurns = nil
                if self.isDrawn { self.continueDocumentLayout() }
            }
            return
        }
        guard let link = displayLink(target: self, selector: #selector(layoutFrame(_:))) else { return }
        link.add(to: .main, forMode: .common)
        layoutLink = link
    }

    @objc private func layoutFrame(_ link: CADisplayLink) {
        if !layoutStep() { stopLayout() }
    }

    private func layoutStep() -> Bool {
        guard !scrollView.inLiveResize else { return false }
        if slide() { return true }
        if layoutOffset != nil {
            keepingPlace(editStart: lengths.count, removed: 0, inserted: 0) {
                refitViewport()
                advanceDocumentLayout()
            }
        } else if historyHeightOwed {
            historyHeightOwed = false
            if !following, !liveScrolling {
                moving {
                    layout.textViewportLayoutController.layoutViewport()
                    sizeViewToEnd()
                }
            }
            restorePlace()
        } else {
            return false
        }
        return true
    }

    private func stopLayout() {
        layoutLink?.invalidate()
        layoutLink = nil
        layoutTurns?.cancel()
        layoutTurns = nil
    }

    func viewHeight(asked: CGFloat) -> CGFloat { heldHeight ?? asked }

    private func sizeViewToEnd() {
        guard let last = lastFragmentFrame(ensuringLayout: true) else { return }
        setDocumentHeight(ceil(documentEnd(last)))
    }

    private func setDocumentHeight(_ height: CGFloat) {
        heldHeight = height
        if textView.frame.height != height {
            textView.setFrameSize(NSSize(width: textView.frame.width, height: height))
        }
    }

    private func hold(end: CGFloat) -> Bool {
        let resized = textView.frame.height != end
        setDocumentHeight(end)
        let y = stop(at: endOrigin(end) + restingTop) - restingTop
        let moved = abs(clip.bounds.origin.y - y) > 0.01
        if moved { scroll(toOriginY: y) }
        return resized || moved
    }

    override func landAtEnd() {
        grown = false
        moving {
            if shown.blocks.isEmpty { heldHeight = nil }
            var changed = false
            for _ in 0..<8 {
                guard let end = measuredEnd(), hold(end: end) else { break }
                changed = true
                layout.textViewportLayoutController.layoutViewport()
            }
            guard changed else { return }
            textView.needsDisplay = true
            placeHostedViews()
        }
    }

    override var textOrigin: CGPoint { textView.textContainerOrigin }
    override var holdsScroll: Bool { liveScrolling || super.holdsScroll }
    override var hasMoreLayout: Bool { historyHeightOwed && layoutOffset != nil }
    override func shiftScroll(by shift: CGFloat) {
        let target = clip.bounds.origin.y + shift
        if target > maxOriginY, historyHeightOwed {
            setDocumentHeight(ceil(target + clip.bounds.height - scrollView.contentInsets.bottom))
        }
        scroll(toOriginY: target)
    }
    override func willRestorePlace() { sizeViewToEnd() }

    override func open() {
        guard pendingOpen, !shown.blocks.isEmpty, scrollView.bounds.height > 0, textView.frame.width > 0 else { return }
        moving {
            pendingOpen = false
            following = holdsEnd
            landAtEnd()
        }
        if let asked = pendingReveal { reveal(asked) }
        else if pendingPlace != nil { restorePlace() }
        else if keepsPlace, !holdsConversation, answer == nil {
            seeksUnread = true
            openAtUnread()
        }
        didMove()
        placeHostedViews()
        releaseOpening()
    }

    func scrollViewDidLayout() {
        submitReader()
        if pendingOpen { open() }
        if pendingReveal?.readAnswer == true, isDrawn { revealIfAsked() }
        viewportDidLayout()
    }

    func didPaint() {
        noteSight()
        guard openingHeld, isDrawn, !pendingOpen, !shown.blocks.isEmpty else { return }
        openingStands()
        guard let opening else { return }
        self.opening = nil
        let took = ContinuousClock.now - opening.at
        positionLog.notice("painted in \(took / .milliseconds(1), format: .fixed(precision: 1)) ms, held=\(opening.held)")
    }

    func viewportDidLayout() {
        guard !pendingOpen, !selfMoving else {
            requestRestyle()
            return
        }
        followAgain()
        if following, !holdsScroll { landAtEnd() }
        _ = recordPlace()
        didMove()
    }

    @objc private func clipMoved(_ note: Notification) {
        if !selfMoving, !pendingOpen { _ = recordPlace() }
        if model.hover != nil || model.codeCopy != nil || model.openWords != nil {
            if selfMoving { rehover() } else { setHover(nil, code: nil); model.openWords = nil }
        }
        didMove()
    }

    @objc private func liveScrollStarted(_ note: Notification) {
        liveScrolling = true
        grown = false
        answer = nil
        pendingPlace = nil
        seeksUnread = false
        readerTookOver()
        releaseLayoutPlace()
    }

    @objc private func liveScrollMoved(_ note: Notification) {
        guard !pendingOpen else { return }
        readerMove { }
    }

    @objc private func liveScrollEnded(_ note: Notification) {
        liveScrolling = false
        guard !pendingOpen else { return }
        readerMove(toward: unreadRow) { }
        keepingPlace(editStart: lengths.count, removed: 0, inserted: 0) {}
        continueDocumentLayout()
        rehover()
        noteSight()
    }

    override func didMove() {
        refreshTurnLine()
        showScroller()
        if let handle, handle.controller === self, handle.isAtEnd != atEnd { handle.isAtEnd = atEnd }
        requestRestyle()
        continueDocumentLayout()
        markFound()
        showHand()
        noteSight()
        if !completeDocument, !selfMoving, isShort { fillNear() }
    }

    private var isShort: Bool {
        guard !shown.blocks.isEmpty else { return true }
        return lastFragmentFrame(ensuringLayout: false).map { documentEnd($0) <= readingBottom - readingTop } ?? false
    }

    override func attachment(blockID: String, ref: TranscriptAttachmentRef, role: String) -> NSTextAttachment {
        attachments.attachment(blockID: blockID, ref: ref, role: role)
    }

    override func attachmentIsVacant(_ blockID: String) -> Bool { attachments.box(blockID)?.model.isVacant == true }
    override func growAttachments(_ progress: (CFTimeInterval) -> CGFloat) -> Bool { attachments.grow(progress) }
    override func growthEased(since start: CFTimeInterval) -> CGFloat { NativeAgentMotion.eased(since: start) }
    override var turning: (blockID: String, byTop: Bool)? { attachments.turning.map { ($0.blockID, $0.byTop) } }
    override func forgetAttachments(_ blockIDs: Set<String>) { attachments.forget(blockIDs) }
    override func setAsideAttachments(_ blockIDs: Set<String>) { attachments.setAside(blockIDs) }
    override func sentStand(_ messageIDs: Set<String>) {
        Task { [weak appModel] in appModel?.sentStands(messageIDs) }
    }
    override func placeHosted(_ frames: [String: CGRect], quotes: [String: QuoteHeader]) {
        attachments.place(frames, in: textView, below: turnLineHost)
        placeQuotes(quotes, in: textView, below: turnLineHost)
    }

    override func copyQuote(_ text: String) {
        showToast(MacClipboard.copy(text) ? "Copied" : MacClipboard.copyFailure)
    }

    override func didReveal(row: String) { print?.revealed(row: row) }

    override func pressIssue(_ issue: String?) { model.pressIssue = issue }
    override func stepFailed(issue: String, cause: String) {
        model.pressIssue = issue
        cancelHistoryCommands()
    }

    override func didTake(_ step: TranscriptPressStep) {
        completeDocument = step.complete
        pageRows = step.pageRows
        model.waitingForScript = false
    }

    override func didLay(_ step: TranscriptPressStep) {
        judgeHand(after: step)
        readOpenWords(changedBy: step)
        if hasMoreLayout, !following, !pendingOpen, step.edits.first?.start == 0 {
            moving { layout.textViewportLayoutController.layoutViewport() }
            keepingPlace(editStart: lengths.count, removed: 0, inserted: 0) {}
        }
        revealIfAsked()
        restorePlace()
        reachUnread()
        drawSent(appModel?.chatSent[sessionID] ?? [])
        if step.issue != nil {
            cancelHistoryCommands()
        } else {
            if pageRows != nil || completeDocument {
                let actions = openingActions
                openingActions.removeAll()
                for action in actions { action() }
            }
            if isDrawnWhole, !missesStart {
                let actions = startActions
                startActions.removeAll()
                for action in actions { action() }
            }
            if completeDocument {
                let actions = completeActions
                completeActions.removeAll()
                for action in actions { action() }
            } else if hasPendingDocumentCommand {
                reachAll()
            } else if shown.blocks.isEmpty || !following && !historyHeightOwed {
                fillNear()
            }
            model.waitingForCompleteDocument = asksForHistory
        }
        if !step.edits.isEmpty { handle?.find.refresh() }
        didMove()
        releaseOpening()
    }


    func changeContainerWidth(_ width: CGFloat, _ change: () -> Void) {
        let live = scrollView.inLiveResize
        if width.rounded() != containerWidth.rounded() { forgetFits() }
        let band = viewportBand(wide: !live)
        keepingPlace(editStart: lengths.count, removed: 0, inserted: 0) {
            change()
            containerWidth = width
            attachments.follow(columnWidth: replyWidth, dragged: live)
            if let band { refit(band) }
            layoutOffset = 0
        }
        layout.textViewportLayoutController.layoutViewport()
        textView.needsDisplay = true
        placeHostedViews()
        if live {
            widthRestyleOwed = true
        } else {
            drawSent(appModel?.chatSent[sessionID] ?? [])
            continueDocumentLayout()
        }
        guard !widthRestylePending else { return }
        widthRestylePending = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.widthRestylePending = false
            if !self.scrollView.inLiveResize { self.restyleForWidth() }
        }
    }

    func liveResizeEnded() {
        guard widthRestyleOwed else { continueDocumentLayout(); return }
        settleWidth()
    }

    private func settleWidth() {
        widthRestyleOwed = false
        attachments.dragEnded()
        continueDocumentLayout()
        restyleForWidth()
    }

    private func restyleForWidth() {
        if let environment {
            attachments.update(hostedData, environment: environment, columnWidth: replyWidth)
        }
        drawSent(appModel?.chatSent[sessionID] ?? [])
    }

    override func fitStyle(_ block: TranscriptBlock) throws -> NSParagraphStyle? {
        guard case .user = block.kind else { return nil }
        let width = containerWidth.rounded()
        if fitter?.width != width || fitter?.scale != scale {
            fitter = (width, scale, TranscriptRenderer(width: width, look: .mac(scale: scale)))
        }
        return try fitter?.renderer.style(block)
    }

    private func requestRestyle() {
        guard let print else { return }
        if widthRestyleOwed, !scrollView.inLiveResize { return settleWidth() }
        guard Double(scale) != lastGeometry?.scale else { return }
        let next = geometry
        guard next.viewportHeight.isFinite, next.viewportHeight > 0 else { return }
        lastGeometry = next
        print.resize(next)
    }

    private func setInsets(top: CGFloat, bottom: CGFloat) {
        let insets = scrollView.contentInsets, room = finding.room
        guard insets.top != top + room || insets.bottom != bottom else { return }
        keepingPlace(editStart: lengths.count, removed: 0, inserted: 0) {
            scrollView.contentInsets = NSEdgeInsets(top: top + room, left: 0, bottom: bottom, right: 0)
            scrollView.updateFade()
        }
    }

    private func scaleChanged() {
        let next = TranscriptTextScale.scale
        guard next != scale else { return }
        scale = next
        turnLineBox.scale = next
        drawSent(appModel?.chatSent[sessionID] ?? [])
        requestRestyle()
    }


    override var revealsAtOnce: Bool { quiet || reduceMotion || !isDrawn }

    override func displayLink(target: Any, selector: Selector) -> CADisplayLink? {
        textView.displayLink(target: target, selector: selector)
    }

    override var revealBottom: CGFloat? {
        guard handle?.above.isAbove != true else { return nil }
        return turnLineRide?.lowerBound ?? readingBottom - floatingLift
    }

    override func foldWillToggle(_ group: String, open: Bool) {
        FaceLinkLog.moves(.fold)
        if open { attachments.readAgain(group) }
    }
}
