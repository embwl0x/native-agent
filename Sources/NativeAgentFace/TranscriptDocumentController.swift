import CoreFoundation
import CoreGraphics
import ObjectiveC
import QuartzCore
import AppKit
import Foundation
import Observation
import NativeAgentShared
import SwiftUI
// Blueprint: | `TranscriptDocumentController.swift` | Mac transcript geometry, layout, painting, and reader receipts |

@MainActor
final class TranscriptDocumentController: TranscriptReaderCore, NSTextViewDelegate {
    let scrollView = TranscriptDocumentScrollView()
    let textView: TranscriptTextView
    let attachments = TranscriptAttachments()
    let model: TranscriptDocumentModel
    private weak var handle: TranscriptDocumentHandle?
    private(set) var appModel: AppModel?
    private var environment: EnvironmentValues?

    private(set) var sessionID = ""
    private var presentation = ""
    private var readerRequested = false
    private var actTask: Task<Void, Never>?
    private var pendingActs: [UUID: Task<Void, Never>] = [:]
    private var lastGeometry: TranscriptReaderGeometry?
    private var inlineChanges: Task<Void, Never>?
    var speechChanges: Task<Void, Never>?
    private(set) var data = TranscriptAttachmentData(sessionID: "", conversation: nil)

    private(set) var containerWidth = TranscriptMetrics.column
    private var pressWidth = TranscriptMetrics.column
    private var scaleObserver: NotificationCenter.ObservationToken?
    private var displayOptionsObserver: NotificationCenter.ObservationToken?
    private var scale = TranscriptTextScale.value * BoardGeometry.macTextScale
    private var quiet = false
    private var reduceMotion = false
    private var pageVisible = true
    /// The last measured end. NSTextView sizes itself to TextKit's usage estimate, which guesses at paragraphs it has not laid out and can
    /// fall far short of the last line, so the estimate never shrinks the view below this.
    private var heldHeight: CGFloat?
    private var layoutOffset: Int?
    private var layoutPassOwed = false
    private var liveScrolling = false
    private var firstPaintOwed = true
    private(set) var completeDocument = false
    var completeRequested = false
    var completeActions: [@MainActor () -> Void] = []
    private var reportedFirstRender: Set<String> = []
    var pendingReveal: String?
    private var widthRestylePending = false
    private var widthRestyleOwed = false
    /// The strip the hover bar hangs in below its message (text-view y range): the pointer crossing it keeps that message's bar.
    var hoverReach: ClosedRange<CGFloat>?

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
                   rules: TranscriptReaderRules(maxLagBytes: ChatStreamPacer.maxLagBytes, layoutAboveOnlyWhenBlocksChange: true,
                                                foldFollowsEnd: true, copySkipsEmptyParagraphs: false))
        model.controller = self
        configureViews()
        attachments.heightChanged = { [weak self] blockID in self?.relayoutAttachment(blockID) }
        attachments.openExchange = { [weak self] exchange in self?.openExchange(exchange) }
        attachments.retryMessage = { [weak self] message in self?.regenerate(message) }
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
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.isAutomaticLinkDetectionEnabled = false
        // Links colour themselves where they are drawn (a fold headline keeps its own ink); the view only adds the hand.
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

        scrollView.controller = self
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.contentView.drawsBackground = false
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        scrollView.findBarPosition = .aboveContent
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
        scaleObserver = center.addObserver(of: nil, for: TranscriptTextScale.Changed.self) { [weak self] _ in
            self?.scaleChanged()
        }
        let workspace = NSWorkspace.shared
        displayOptionsObserver = workspace.notificationCenter.addObserver(
            of: nil, for: NSWorkspace.AccessibilityDisplayOptionsDidChangeMessage.self
        ) { [weak self] _ in
            self?.scaleChanged()
        }
    }

    deinit {
        inlineChanges?.cancel()
        speechChanges?.cancel()
    }

    func dismantle() {
        stopLink()
        speechChanges?.cancel()
        speechChanges = nil
        releaseReader()
        scaleObserver = nil
        displayOptionsObserver = nil
        NotificationCenter.default.removeObserver(self)
        if handle?.controller === self { handle?.controller = nil }
        model.controller = nil
    }

    /// Hidden or offscreen copies never take keys.
    var isActive: Bool { pageVisible && !quiet }


    func update(
        sessionID: String, presentation: String, topInset: CGFloat, bottomInset: CGFloat,
        environment: EnvironmentValues, appModel: AppModel, handle: TranscriptDocumentHandle?
    ) {
        self.appModel = appModel
        self.environment = environment
        quiet = environment.quietOffscreenRead
        let captureReader = quiet ? environment.quietTranscriptReader : nil
        guard !quiet || captureReader != nil else {
            model.pressIssue = "The offscreen transcript has no prepared reader."
            return
        }
        reduceMotion = environment.accessibilityReduceMotion
        pageVisible = environment.chatPageIsVisible
        // A page under another is hidden, not only transparent, so nothing about it answers the pointer.
        textView.enclosingScrollView?.isHidden = !pageVisible
        if self.handle !== handle {
            if self.handle?.controller === self { self.handle?.controller = nil }
            self.handle = handle
            handle?.controller = self
            if let asked = handle?.pendingReveal {
                handle?.pendingReveal = nil
                pendingReveal = asked
            }
        }
        if sessionID != self.sessionID || presentation != self.presentation || captureReader.map({ $0 != readerID }) == true {
            self.presentation = presentation
            resetSession(sessionID, reader: captureReader)
        }
        attachments.updateEnvironment(environment)

        setInsets(top: topInset, bottom: bottomInset)
        submitReader()
        if pendingOpen { open() }
        revealIfAsked()
    }

    /// Reader commands share one ordered chain, including release after the last acknowledgement.
    func send(_ act: FaceAct, settlement: Bool = false) {
        guard !quiet else { return }
        guard let client = appModel?.client else {
            model.pressIssue = "The transcript has no face connection."
            return
        }
        let previous = actTask
        let model = model
        let reader = readerID
        let request = UUID()
        let task = Task { [weak self] in
            defer { self?.pendingActs.removeValue(forKey: request) }
            await previous?.value
            do {
                try Task.checkCancellation()
                try TranscriptFaceReply.acknowledged(try await client.act(act))
            } catch is CancellationError {
                // Reader closure cancels work; release remains ordered behind its settlement.
            } catch {
                if let self, self.readerID == reader {
                    model.commandIssue = error.localizedDescription
                    if case .transcriptReceipt(_, .complete) = act {
                        self.completeRequested = false
                        self.completeActions.removeAll()
                        model.waitingForCompleteDocument = false
                    }
                }
            }
        }
        actTask = task
        if !settlement { pendingActs[request] = task }
    }

    private var geometry: TranscriptReaderGeometry {
        TranscriptReaderGeometry(reader: readerID, width: pressWidth, scale: scale, viewportHeight: clip.bounds.height, viewport: viewportBlocks())
    }

    private func submitReader() {
        guard !quiet, appModel != nil, !sessionID.isEmpty, !readerRequested, clip.bounds.height > 0, textView.frame.width > 0 else { return }
        let font = NSFont.systemFont(ofSize: (ShellType.captionSize * scale).rounded(), weight: .regular)
        let line = max(1, font.ascender - font.descender + font.leading)
        guard let count = Int(exactly: ceil(clip.bounds.height / line)) else {
            model.pressIssue = "The transcript viewport has an invalid height. Resize the window."
            return
        }
        readerRequested = true
        lastGeometry = geometry
        send(.openTranscriptReader(TranscriptReaderRequest(session: sessionID, presentation: presentation,
            geometry: geometry, openingParagraphCount: max(1, count))))
    }

    private func releaseReader() {
        releaseFeedSelection()
        inlineChanges?.cancel()
        inlineChanges = nil
        for task in pendingActs.values { task.cancel() }
        pendingActs = [:]
        if readerRequested { send(.releaseTranscriptReader(reader: readerID), settlement: true) }
        readerRequested = false
    }

    private func resetSession(_ id: String, reader: UUID?) {
        // A search belongs to the chat it was asked in.
        if scrollView.isFindBarVisible { textView.findInCompleteDocument(.hideFindInterface) }
        releaseReader()
        if let reader { readerID = reader } else { readerID = UUID() }
        appliedScript = nil
        sessionID = id
        pendingOpen = true
        following = true
        heldHeight = nil
        layoutOffset = nil
        liveScrolling = false
        firstPaintOwed = true
        completeDocument = false
        completeRequested = false
        completeActions.removeAll()
        model.waitingForCompleteDocument = false
        reportedFirstRender = []
        clearDocument()
        model.pressIssue = nil
        model.conversationIssue = nil
        data = TranscriptAttachmentData(sessionID: id, conversation: nil)
        model.commandIssue = nil
        model.waitingForScript = true
        lastGeometry = nil
        observeConversation()
        observeFeed()
        setHover(nil, code: nil)
    }

    private var replyWidth: CGFloat { containerWidth - 2 * TranscriptMetrics.gutter }

    override var feed: FaceFeed? { appModel?.face }
    override var feedSession: String? { sessionID }
    override var isCurrentReader: Bool { model.controller === self }

    private func observeConversation() {
        guard let appModel else { return }
        let id = readerID
        let session = sessionID
        let selection = appModel.face.slot(.conversation(session: session)).selection("inline", as: ConversationFace.self) {
            TranscriptAttachmentData(sessionID: session, conversation: $0)
        }
        applyConversation(selection.part)
        let changes = Observations { selection.part }
        inlineChanges = Task { [weak self] in
            for await value in changes {
                guard !Task.isCancelled, let self, readerID == id, model.controller === self else { return }
                if value != data { applyConversation(value) }
            }
        }
    }

    private func applyConversation(_ value: TranscriptAttachmentData) {
        data = value
        if let environment { attachments.update(data, environment: environment, columnWidth: replyWidth) }
        if case .unavailable(let failure)? = data.state { model.conversationIssue = failure.localizedDescription }
        else { model.conversationIssue = nil }
        textView.needsDisplay = true
        rehover()
    }


    var clip: NSClipView { scrollView.contentView }
    override var readingTop: CGFloat { clip.bounds.minY + scrollView.contentInsets.top }
    private var readingBottom: CGFloat { clip.bounds.maxY - scrollView.contentInsets.bottom }
    private var maxOriginY: CGFloat {
        max(-scrollView.contentInsets.top, textView.frame.height + scrollView.contentInsets.bottom - clip.bounds.height)
    }
    override var reachesEnd: Bool? {
        guard let last = lastFragmentFrame(ensuringLayout: true) else { return shown.blocks.isEmpty ? true : nil }
        return documentEnd(last) - readingBottom <= 1 || textView.frame.height - readingBottom <= 1
    }

    func scroll(toOriginY y: CGFloat) {
        let clamped = min(max(y, -scrollView.contentInsets.top), maxOriginY)
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: clamped))
        scrollView.reflectScrolledClipView(clip)
    }

    /// Reader actions own their landed position; synchronous TextKit corrections cannot pin over the move.
    func readerMove<Result>(onlyIfScrolled: Bool = false, _ change: () -> Result) -> Result {
        guard !selfMoving else { return change() }
        let origin = clip.bounds.origin
        return moving {
            let result = change()
            if !pendingOpen, !onlyIfScrolled || clip.bounds.origin != origin { readerDidMove() }
            return result
        }
    }

    private func readerDidMove() {
        guard let reached = reachesEnd else { didMove(); return }
        following = reached
        if following, !liveScrolling { landAtEnd() }
        if readingTop <= clip.bounds.height { requestCompleteDocument() }
        didMove()
    }

    private func documentEnd(_ last: CGRect) -> CGFloat {
        last.maxY + textView.textContainerOrigin.y + textView.textContainerInset.height
    }

    /// The document's end, measured from half a reading area up: the top of that run plus the heights of its paragraphs. A fragment's height
    /// is real once laid out, but its position stays stale until the viewport reaches it, and the viewport stops at the view's bottom, so an
    /// end read from the last fragment's position can seat the view short of paragraphs that then never get placed. Half a reading area keeps
    /// the run's top on screen, where its position is real, once the reader is at the end. The work is the same however long the conversation is.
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

    /// TextKit places a paragraph only when the viewport reaches it and guesses everywhere else, and those guesses are what jump. So the
    /// whole document is laid out in order, from the first paragraph an edit changed: a short chat in one pass, a long one a slice per
    /// turn of the run loop, in its default mode so a scroll or a key always goes first.
    override func layOutDocument(fromBlock block: Int) {
        guard let start = starts().indices.contains(block) ? start(block) : starts().last else { return }
        layoutOffset = min(layoutOffset ?? start, start)
        advanceDocumentLayout()
    }

    private func advanceDocumentLayout() {
        guard let offset = layoutOffset, let from = location(at: offset) else { layoutOffset = nil; return }
        let deadline = CACurrentMediaTime() + 0.006
        var reached = offset
        _ = layout.enumerateTextLayoutFragments(from: from, options: [.ensuresLayout]) { fragment in
            reached = self.content.offset(from: self.content.documentRange.location, to: fragment.rangeInElement.endLocation)
            return CACurrentMediaTime() < deadline
        }
        layoutOffset = reached > offset && reached < storage.length ? reached : nil
    }

    override func continueDocumentLayout() {
        guard layoutOffset != nil, !layoutPassOwed else { return }
        layoutPassOwed = true
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.layoutPassOwed = false
                guard self.layoutOffset != nil else { return }
                self.keepingPlace(editStart: self.lengths.count, removed: 0, inserted: 0, layoutAbove: false) { self.advanceDocumentLayout() }
                self.continueDocumentLayout()
            }
        }
        // A block performed on a run loop does not wake it, and an idle window would leave the rest unplaced.
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    /// The view's height is the measured end, whatever TextKit's usage estimate asks for: it misses by a factor of two either way.
    func viewHeight(asked: CGFloat) -> CGFloat { heldHeight ?? asked }

    /// A reader away from the end keeps their place: the view takes the end's height and the clip stays where it is.
    private func sizeViewToEnd() {
        guard let last = lastFragmentFrame(ensuringLayout: false) else { return }
        heldHeight = ceil(documentEnd(last))
        if let heldHeight, textView.frame.height != heldHeight {
            textView.setFrameSize(NSSize(width: textView.frame.width, height: heldHeight))
        }
    }

    private func hold(end: CGFloat) -> Bool {
        heldHeight = end
        let resized = textView.frame.height != end
        if resized { textView.setFrameSize(NSSize(width: textView.frame.width, height: end)) }
        let y = max(-scrollView.contentInsets.top, end + scrollView.contentInsets.bottom - clip.bounds.height)
        let moved = abs(clip.bounds.origin.y - y) > 0.01
        if moved { scroll(toOriginY: y) }
        return resized || moved
    }

    /// The one way to the end, from anywhere: opening, Latest, growth while following. Laying out the viewport the move shows can replace
    /// estimates and move the end, so landing repeats until a pass moves nothing. A viewport that holds the end has nothing left to replace.
    override func landAtEnd() {
        moving {
            if shown.blocks.isEmpty { heldHeight = nil }
            var changed = false
            var passes = 0
            while let end = measuredEnd(), hold(end: end) {
                changed = true
                passes += 1
                guard passes < 8 else { break }
                layout.textViewportLayoutController.layoutViewport()
            }
            guard changed else { return }
            textView.needsDisplay = true
            placeHostedViews()
        }
    }

    override var textOrigin: CGPoint { textView.textContainerOrigin }
    override var holdsScroll: Bool { liveScrolling }
    override func shiftScroll(by shift: CGFloat) { scroll(toOriginY: clip.bounds.origin.y + shift) }
    override func willRestorePlace() { sizeViewToEnd() }

    override func open() {
        guard pendingOpen, !shown.blocks.isEmpty, scrollView.bounds.height > 0, textView.frame.width > 0 else { return }
        moving {
            pendingOpen = false
            following = true
            landAtEnd()
        }
        if let asked = pendingReveal { reveal(asked) }
        didMove()
        placeHostedViews()
    }

    func scrollViewDidLayout() {
        submitReader()
        if pendingOpen { open() }
        viewportDidLayout()
    }

    func didPaint() {
        noteFirstRender()
        guard firstPaintOwed, !pendingOpen, !shown.blocks.isEmpty, let script = appliedScript else { return }
        firstPaintOwed = false
        send(.transcriptReceipt(reader: readerID, receipt: .painted(script: script)))
    }

    /// TextKit can move its estimated viewport without changing the document view's height.
    func viewportDidLayout() {
        guard !pendingOpen, !selfMoving else {
            requestRestyle()
            return
        }
        if following, !liveScrolling { landAtEnd() }
        didMove()
    }

    @objc private func clipMoved(_ note: Notification) {
        if model.hover != nil || model.codeCopy != nil { rehover() }
        didMove()
    }

    @objc private func liveScrollStarted(_ note: Notification) { liveScrolling = true }

    @objc private func liveScrollMoved(_ note: Notification) {
        guard !pendingOpen else { return }
        readerMove { }
    }

    @objc private func liveScrollEnded(_ note: Notification) {
        liveScrolling = false
        guard !pendingOpen else { return }
        readerMove { }
    }

    override func didMove() {
        // A document leaving for the empty room is still laid out for a moment and shares this handle; only the handle's own view speaks through it.
        if let handle, handle.controller === self, handle.isAtEnd != following { handle.isAtEnd = following }
        requestRestyle()
        // A folded tail can show its beginning and end together, leaving no room to scroll toward earlier messages.
        if !pendingOpen, !selfMoving, appliedScript != nil, model.pressIssue == nil, model.commandIssue == nil,
           let last = lastFragmentFrame(ensuringLayout: false), documentEnd(last) <= readingBottom - readingTop {
            requestCompleteDocument()
        }
    }

    /// Only glyphs drawn in a visible reader can claim the body's turn milestone.
    private func noteFirstRender() {
        guard isActive, textView.window?.occlusionState.contains(.visible) == true, !pendingOpen,
              let target = data.visibleReply, !reportedFirstRender.contains(target.turn), let script = appliedScript,
              let viewport = layout.textViewportLayoutController.viewportRange else { return }
        let from = content.offset(from: content.documentRange.location, to: viewport.location)
        let to = content.offset(from: content.documentRange.location, to: viewport.endLocation)
        guard to > from else { return }
        let visible = NSRange(location: from, length: to - from)
        let drawn = shown.blocks.indices.contains { position in
            let block = shown.blocks[position]
            guard block.messageID == target.message, !hiddenLive.contains(block.id), block.foldGroup == nil,
                  ChatTranscriptPresentation.hasVisibleText(block.source) else { return false }
            switch block.kind {
            case .reply, .code: break
            default: return false
            }
            let intersection = NSIntersectionRange(visible, NSRange(location: start(position), length: lengths[position]))
            return intersection.length > 0
                && ChatTranscriptPresentation.hasVisibleText(storage.attributedSubstring(from: intersection).string)
        }
        guard drawn else { return }
        reportedFirstRender.insert(target.turn)
        send(.firstVisibleReply(.init(reader: readerID, session: sessionID, message: target.message, turn: target.turn, script: script, visible: true)))
    }


    override func attachment(blockID: String, ref: TranscriptAttachmentRef, role: String) -> NSTextAttachment {
        attachments.attachment(blockID: blockID, ref: ref, role: role)
    }

    override func forgetAttachments(_ blockIDs: Set<String>) { attachments.forget(blockIDs) }
    override func placeHosted(_ frames: [String: CGRect]) { attachments.place(frames, in: textView) }

    override func acknowledge(_ receipt: TranscriptReaderReceipt) {
        send(.transcriptReceipt(reader: readerID, receipt: receipt.face))
    }

    override func pressIssue(_ issue: String?) { model.pressIssue = issue }
    override func scriptFailed(issue: String, cause: String) { model.pressIssue = issue }

    override func didAcceptScript(_ packet: TranscriptPressEdits) {
        completeDocument = packet.complete
        model.waitingForScript = false
    }

    override func didApplyScript(_ packet: TranscriptPressEdits) {
        revealIfAsked()
        if completeDocument {
            completeRequested = false
            model.waitingForCompleteDocument = false
            let actions = completeActions
            completeActions.removeAll()
            for action in actions { action() }
        } else if packet.issue != nil {
            completeRequested = false
            completeActions.removeAll()
            model.waitingForCompleteDocument = false
        }
        didMove()
    }


    /// The column narrowed or widened: the text reflows in place and the bubbles re-measure on the next turn of the run loop,
    /// because the storage must not be edited inside the view's own layout.
    func changeContainerWidth(_ width: CGFloat, _ change: () -> Void) {
        keepingPlace(editStart: lengths.count, removed: 0, inserted: 0, layoutAbove: false) {
            change()
            layOutDocument(fromBlock: 0)
        }
        continueDocumentLayout()
        containerWidth = width
        // While the window is dragged, the bubbles on screen follow the column on the next turn of the run loop, so they move with the text
        // they sit in; every bubble is measured once more, and the reader restyled, when the user lets go.
        guard !scrollView.inLiveResize else {
            widthRestyleOwed = true
            guard !widthRestylePending else { return }
            widthRestylePending = true
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.widthRestylePending = false
                self.attachments.follow(columnWidth: self.replyWidth)
            }
            return
        }
        guard !widthRestylePending else { return }
        widthRestylePending = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.widthRestylePending = false
            self.restyleForWidth()
        }
    }

    func liveResizeEnded() {
        guard widthRestyleOwed else { requestRestyle(); return }
        widthRestyleOwed = false
        restyleForWidth()
    }

    private func restyleForWidth() {
        pressWidth = containerWidth
        if let environment {
            attachments.update(data, environment: environment, columnWidth: replyWidth)
        }
        requestRestyle()
    }

    private func requestRestyle() {
        guard readerRequested else { return }
        let previous = lastGeometry
        let resized = Double(pressWidth) != previous?.width || Double(scale) != previous?.scale
        guard resized || (!scrollView.inLiveResize && !widthRestyleOwed) else { return }
        let next = geometry
        if resized {
            guard next.viewportHeight.isFinite, next.viewportHeight > 0 else { return }
            lastGeometry = next
            send(.resizeTranscriptReader(next))
        } else if next.viewport != previous?.viewport {
            lastGeometry = next
            send(.transcriptReceipt(reader: readerID, receipt: .viewport(blocks: next.viewport)))
        }
    }

    private func setInsets(top: CGFloat, bottom: CGFloat) {
        let insets = scrollView.contentInsets
        guard insets.top != top || insets.bottom != bottom else { return }
        keepingPlace(editStart: lengths.count, removed: 0, inserted: 0, layoutAbove: false) {
            scrollView.contentInsets = NSEdgeInsets(top: top, left: 0, bottom: bottom, right: 0)
            scrollView.updateFade()
        }
    }

    private func scaleChanged() {
        let next = TranscriptTextScale.value * BoardGeometry.macTextScale
        guard next != scale else { return }
        scale = next
        requestRestyle()
    }


    /// Hidden, offscreen and Reduce Motion copies show the current words at once; otherwise the display link paces them in.
    override var revealsAtOnce: Bool { quiet || reduceMotion || !pageVisible || textView.window == nil }

    override func displayLink(target: Any, selector: Selector) -> CADisplayLink? {
        textView.displayLink(target: target, selector: selector)
    }

    override func applyReveal(including previousReveal: [String] = []) {
        let changes = revealChanges(including: previousReveal)
        guard let first = changes.first else { return }
        moving {
            let origin = clip.bounds.origin
            splice(changes, coalesced: true)
            guard !pendingOpen else { return }
            if following && !liveScrolling {
                landAtEnd()
            } else {
                layOutDocument(fromBlock: first.position)
                sizeViewToEnd()
                if clip.bounds.origin != origin { scroll(toOriginY: origin.y) }
            }
        }
        continueDocumentLayout()
        if pendingOpen { open() }
        didMove()
    }

    /// A fold headline's link toggles its run; every other link opens as the system opens it.
    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        guard let group = TranscriptFoldLink.group(link) else { return false }
        setFold(group, open: !folds.openFolds.contains(group))
        return true
    }

    override func foldWillToggle(rows: [String], open: Bool) {
        send(.setTranscriptFold(reader: readerID, rows: rows, expanded: open))
    }

    /// Code, attachments, folds and gap lines are not prose; Writing Tools leaves them alone.
    func textView(_ textView: NSTextView, writingToolsIgnoredRangesInEnclosingRange enclosingRange: NSRange) -> [NSValue] {
        let range = NSIntersectionRange(enclosingRange, NSRange(location: 0, length: storage.length))
        let prose: Set<String> = [TranscriptParagraph.user.rawValue, TranscriptParagraph.reply.rawValue, TranscriptParagraph.heading.rawValue,
                                  TranscriptParagraph.quote.rawValue, TranscriptParagraph.listItem.rawValue]
        var ignored: [NSValue] = []
        storage.enumerateAttribute(TranscriptKey.kind, in: range) { value, run, _ in
            if let kind = value as? String, !prose.contains(kind) { ignored.append(NSValue(range: run)) }
        }
        return ignored
    }
}
