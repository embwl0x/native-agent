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
// Blueprint: | `TranscriptDocumentController.swift` | Mac transcript geometry, layout, painting, reader receipts and each conversation's reading place |

@MainActor
final class TranscriptDocumentController: TranscriptReaderCore, NSTextViewDelegate {
    let scrollView = TranscriptDocumentScrollView()
    let textView: TranscriptTextView
    let attachments = TranscriptAttachments()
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
    private var readerRequested = false
    private var actTask: Task<Void, Never>?
    private var pendingActs: [UUID: (task: Task<Void, Never>, requiredForVisibleReply: Bool)] = [:]
    private var lastGeometry: TranscriptReaderGeometry?
    private var inlineChanges: Task<Void, Never>?
    var speechChanges: Task<Void, Never>?
    private(set) var data = TranscriptAttachmentData(sessionID: "", conversation: nil)

    private(set) var containerWidth = TranscriptMetrics.column
    private var fitter: (width: CGFloat, scale: CGFloat, renderer: TranscriptRenderer)?
    private var scaleObserver: NotificationCenter.ObservationToken?
    private var displayOptionsObserver: NotificationCenter.ObservationToken?
    private(set) var scale = TranscriptTextScale.scale
    private(set) var quiet = false
    private var reduceMotion = false
    private(set) var pageVisible = true
    private var heldHeight: CGFloat?
    private var layoutPassOwed = false
    private(set) var historyHeightOwed = false
    private var liveScrolling = false
    private var firstPaintOwed = true
    private(set) var completeDocument = false
    private(set) var pageRows: Int?
    var requestedPage: Int?
    var openingActions: [@MainActor () -> Void] = []
    var completeActions: [@MainActor () -> Void] = []
    private var reportedFirstRender: Set<String> = []
    var pendingReveal: TranscriptReveal?
    var pendingPlace: TranscriptPlace?
    let positionLog = Logger(subsystem: "NativeAgent", category: "TranscriptPosition")
    private var widthRestylePending = false
    private var widthRestyleOwed = false
    var hoverReach: ClosedRange<CGFloat>?
    var sentDrawing: SentDrawing?
    var sentChips: [String: FaceAttachment] = [:]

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
                                                foldFollowsEnd: true, copySkipsEmptyParagraphs: false))
        model.controller = self
        configureViews()
        attachments.sizesChanged = { [weak self] in self?.relayoutAttachments($0) }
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
        center.addObserver(self, selector: #selector(turnLineWindowChanged(_:)), name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        center.addObserver(self, selector: #selector(windowShown(_:)), name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        center.addObserver(self, selector: #selector(windowShown(_:)), name: RendererProtection.released, object: nil)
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
        keepPlace()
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

    var isActive: Bool { pageVisible && !quiet }


    func update(
        sessionID: String, presentation: String, topInset: CGFloat, bottomInset: CGFloat, floatingLift: CGFloat, pageVisible: Bool,
        environment: EnvironmentValues, appModel: AppModel, handle: TranscriptDocumentHandle?, sent: [SendRequest]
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
        self.pageVisible = pageVisible
        if let scroll = textView.enclosingScrollView {
            if pageVisible {
                scroll.alphaValue = 1
                scroll.isHidden = false
            } else if !scroll.isHidden {
                scroll.alphaValue = 0
                Task { @MainActor [weak self] in
                    guard let self, !self.pageVisible else { return }
                    self.textView.enclosingScrollView?.isHidden = true
                }
            }
        }
        if self.handle !== handle {
            if self.handle?.controller === self { self.handle?.controller = nil }
            self.handle = handle
            handle?.controller = self
        }
        if sessionID != self.sessionID || presentation != self.presentation || captureReader.map({ $0 != readerID }) == true {
            self.presentation = presentation
            resetSession(sessionID, reader: captureReader)
            if handle?.pendingReveal?.session != sessionID { handle?.pendingReveal = nil }
        }
        if let asked = handle?.pendingReveal, asked.session == sessionID {
            handle?.pendingReveal = nil
            reveal(asked)
        }
        attachments.updateEnvironment(environment)
        mountTurnLine(environment: environment)

        setInsets(top: topInset, bottom: bottomInset)
        if self.floatingLift != floatingLift {
            self.floatingLift = floatingLift
            placeTurnLine()
        }
        submitReader()
        drawSent(sent)
        if pendingOpen { open() }
        revealIfAsked()
    }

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
        let operation = if case .transcriptReceipt(_, let receipt) = act { FaceLinkLog.name(receipt) } else { FaceLinkLog.name(act) }
        if case .firstVisibleReply = act {
            pendingActs = pendingActs.filter { !$0.value.requiredForVisibleReply }
        }
        let task = Task { [weak self] in
            defer { self?.pendingActs.removeValue(forKey: request) }
            await previous?.value
            do {
                try Task.checkCancellation()
                let reply = try await client.act(act)
                if case .openTranscriptReader(let opening) = act,
                   case .result(.object(let result)) = reply,
                   case .string(let missing)? = result["missingOpeningMessageID"], missing == opening.openingMessageID {
                    self?.clearMissingPlace(for: opening)
                } else {
                    try TranscriptFaceReply.acknowledged(reply)
                }
                if let self, self.readerID == reader, model.commandOperation == operation { model.commandIssue = nil }
            } catch is CancellationError {
            } catch {
                if let self, self.readerID == reader {
                    model.commandIssue = error.localizedDescription
                    model.commandOperation = operation
                    if case .transcriptReceipt(_, .earlier) = act { self.cancelHistoryCommands() }
                }
            }
        }
        actTask = task
        if !settlement {
            switch act {
            case .openTranscriptReader, .transcriptReceipt(_, .applied):
                pendingActs[request] = (task, requiredForVisibleReply: true)
            default:
                pendingActs[request] = (task, requiredForVisibleReply: false)
            }
        }
    }

    private var geometry: TranscriptReaderGeometry {
        TranscriptReaderGeometry(reader: readerID, width: TranscriptMetrics.column, scale: scale, viewportHeight: clip.bounds.height,
                                 viewport: viewportBlocks())
    }

    private func submitReader() {
        guard !quiet, appModel != nil, !sessionID.isEmpty, !readerRequested, clip.bounds.height > 0, textView.frame.width > 0,
              textView.window?.isVisible != false else { return }
        let font = TranscriptLook.Mac.font(TranscriptLook.Mac.captionSize, scale: scale)
        let line = max(1, font.ascender - font.descender + font.leading)
        guard let count = Int(exactly: ceil(clip.bounds.height / line)) else {
            model.pressIssue = "The transcript viewport has an invalid height. Resize the window."
            return
        }
        readerRequested = true
        lastGeometry = geometry
        send(.openTranscriptReader(TranscriptReaderRequest(session: sessionID, presentation: presentation,
            geometry: geometry, openingParagraphCount: max(1, count), openingMessageID: pendingPlace?.openingMessageID)))
    }

    @objc private func windowShown(_ note: Notification) {
        guard !quiet, let window = note.object as? NSWindow, window === textView.window else { return }
        if window.isVisible { submitReader() }
        else if readerRequested, !RendererProtection.shared.yields(window) { resetSession(sessionID, reader: nil) }
    }

    private func releaseReader() {
        releaseFeedSelection()
        inlineChanges?.cancel()
        inlineChanges = nil
        for pending in pendingActs.values { pending.task.cancel() }
        pendingActs = [:]
        if readerRequested { send(.releaseTranscriptReader(reader: readerID), settlement: true) }
        readerRequested = false
    }

    private func resetSession(_ id: String, reader: UUID?) {
        keepPlace()
        if scrollView.isFindBarVisible { textView.findInCompleteDocument(.hideFindInterface) }
        releaseReader()
        if let reader { readerID = reader } else { readerID = UUID() }
        appliedScript = nil
        sessionID = id
        pendingOpen = true
        following = true
        heldHeight = nil
        layoutOffset = nil
        historyHeightOwed = false
        liveScrolling = false
        forgetTurnLine()
        firstPaintOwed = true
        completeDocument = false
        pageRows = nil
        cancelHistoryCommands()
        pendingPlace = quiet ? nil : handle?.places[id]
        reportedFirstRender = []
        clearDocument()
        model.pressIssue = nil
        model.conversationIssue = nil
        data = TranscriptAttachmentData(sessionID: id, conversation: nil)
        sentDrawing = nil
        sentChips = [:]
        model.commandIssue = nil
        model.waitingForScript = true
        lastGeometry = nil
        observeConversation()
        observeFeed()
        setHover(nil, code: nil)
    }

    private func clearMissingPlace(for opening: TranscriptReaderRequest) {
        guard readerID == opening.geometry.reader, sessionID == opening.session,
              let place = pendingPlace, place.openingMessageID == opening.openingMessageID,
              handle?.places[sessionID] == place else { return }
        pendingPlace = nil
        handle?.places[sessionID] = nil
    }

    private func keepPlace() {
        guard !quiet, let handle, !sessionID.isEmpty, !pendingOpen, !shown.blocks.isEmpty, pendingPlace == nil else { return }
        guard clip.bounds.height > 0 else { return }
        let distance = maxOriginY - clip.bounds.minY
        if distance <= 1 {
            handle.places[sessionID] = nil
        } else {
            moving { layout.textViewportLayoutController.layoutViewport() }
            if let place = topPlace() { handle.places[sessionID] = place }
        }
        positionLog.debug("save distance=\(distance) block=\(handle.places[self.sessionID]?.line.block ?? -1)")
    }

    var replyWidth: CGFloat { containerWidth - 2 * TranscriptMetrics.gutter }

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
        if let environment { attachments.update(hostedData, environment: environment, columnWidth: replyWidth) }
        if case .unavailable(let failure)? = data.state { model.conversationIssue = failure.localizedDescription }
        else { model.conversationIssue = nil }
        textView.needsDisplay = true
        rehover()
    }


    var clip: NSClipView { scrollView.contentView }
    override var readingTop: CGFloat { clip.bounds.minY + scrollView.contentInsets.top }
    var readingBottom: CGFloat { clip.bounds.maxY - scrollView.contentInsets.bottom }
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
        pendingPlace = nil
        releaseLayoutPlace()
        guard let reached = reachesEnd else { didMove(); return }
        following = reached
        if following, !liveScrolling { landAtEnd() }
        if !draggingScroller, readingTop <= clip.bounds.height { requestEarlier() }
        didMove()
    }

    private func documentEnd(_ last: CGRect) -> CGFloat {
        last.maxY + textView.textContainerOrigin.y + turnLineHeight + textView.textContainerInset.height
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
        guard let start = starts().indices.contains(block) ? start(block) : starts().last else { return }
        if pendingPlace != nil || (block == 0 && !pendingOpen && !following) { historyHeightOwed = true }
        layoutOffset = min(layoutOffset ?? start, start)
        if !scrollView.inLiveResize { advanceDocumentLayout() }
    }

    override func continueDocumentLayout() {
        guard layoutOffset != nil || historyHeightOwed, !layoutPassOwed, !scrollView.inLiveResize else { return }
        layoutPassOwed = true
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.layoutPassOwed = false
                guard !self.scrollView.inLiveResize else { return }
                guard self.layoutOffset != nil else {
                    guard self.historyHeightOwed else { return }
                    self.historyHeightOwed = false
                    if !self.following, !self.liveScrolling {
                        self.moving {
                            self.layout.textViewportLayoutController.layoutViewport()
                            self.sizeViewToEnd()
                        }
                    }
                    self.restorePlace()
                    return
                }
                self.keepingPlace(editStart: self.lengths.count, removed: 0, inserted: 0) {
                    self.refitViewport()
                    self.advanceDocumentLayout()
                }
                self.continueDocumentLayout()
            }
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    func viewHeight(asked: CGFloat) -> CGFloat { heldHeight ?? asked }

    private var draggingScroller: Bool { liveScrolling && NSEvent.pressedMouseButtons & 1 != 0 }

    private func sizeViewToEnd() {
        guard !draggingScroller, let last = lastFragmentFrame(ensuringLayout: true) else { return }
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
        let y = max(-scrollView.contentInsets.top, end + scrollView.contentInsets.bottom - clip.bounds.height)
        let moved = abs(clip.bounds.origin.y - y) > 0.01
        if moved { scroll(toOriginY: y) }
        return resized || moved
    }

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
    override var hasMoreLayout: Bool { historyHeightOwed && layoutOffset != nil && !draggingScroller }
    override func shiftScroll(by shift: CGFloat) {
        guard !draggingScroller else { return }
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
            following = true
            landAtEnd()
        }
        if let asked = pendingReveal { reveal(asked) } else { restorePlace() }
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

    @objc private func liveScrollStarted(_ note: Notification) {
        liveScrolling = true
        pendingPlace = nil
        releaseLayoutPlace()
    }

    @objc private func liveScrollMoved(_ note: Notification) {
        guard !pendingOpen else { return }
        readerMove { }
    }

    @objc private func liveScrollEnded(_ note: Notification) {
        liveScrolling = false
        guard !pendingOpen else { return }
        readerMove { }
        keepingPlace(editStart: lengths.count, removed: 0, inserted: 0) {}
    }

    override func didMove() {
        refreshTurnLine()
        if let handle, handle.controller === self, handle.isAtEnd != following { handle.isAtEnd = following }
        requestRestyle()
        if !completeDocument, pageRows != nil, !pendingOpen, !selfMoving, model.commandIssue == nil,
           let last = lastFragmentFrame(ensuringLayout: false), documentEnd(last) <= readingBottom - readingTop {
            requestEarlier()
        }
    }

    private func noteFirstRender() {
        guard readerRequested, isActive, textView.window?.occlusionState.contains(.visible) == true, !pendingOpen,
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
        send(.firstVisibleReply(.init(reader: readerID, session: sessionID, message: target.message,
                                     turn: target.turn, script: script, visible: true)), settlement: true)
    }


    override func attachment(blockID: String, ref: TranscriptAttachmentRef, role: String) -> NSTextAttachment {
        attachments.attachment(blockID: blockID, ref: ref, role: role)
    }

    override func forgetAttachments(_ blockIDs: Set<String>) { attachments.forget(blockIDs) }
    override func sentCarried(_ messageIDs: Set<String>) {
        appModel?.chatSent[sessionID]?.removeAll { request in request.messageID.map { messageIDs.contains($0) } == true }
    }
    override func placeHosted(_ frames: [String: CGRect]) { attachments.place(frames, in: textView, below: turnLineHost) }

    override func acknowledge(_ receipt: TranscriptReaderReceipt) {
        send(.transcriptReceipt(reader: readerID, receipt: receipt.face))
    }

    override func pressIssue(_ issue: String?) { model.pressIssue = issue }
    override func scriptFailed(issue: String, cause: String) {
        model.pressIssue = issue
        cancelHistoryCommands()
    }

    override func didAcceptScript(_ packet: TranscriptPressEdits) {
        completeDocument = packet.complete
        pageRows = packet.pageRows
        if requestedPage != pageRows || completeDocument { requestedPage = nil }
        model.waitingForScript = false
    }

    override func didApplyScript(_ packet: TranscriptPressEdits) {
        if packet.issue == nil, model.commandOperation == "openTranscriptReader" { model.commandIssue = nil }
        if hasMoreLayout, !following, !pendingOpen, packet.edits.first?.start == 0 {
            moving { layout.textViewportLayoutController.layoutViewport() }
            keepingPlace(editStart: lengths.count, removed: 0, inserted: 0) {}
        }
        if completeDocument, let asked = pendingReveal, !shown.blocks.contains(where: { $0.messageID == asked.message }) {
            revealMissing()
        }
        revealIfAsked()
        restorePlace()
        drawSent(appModel?.chatSent[sessionID] ?? [])
        if packet.issue != nil {
            cancelHistoryCommands()
        } else {
            if pageRows != nil || completeDocument {
                let actions = openingActions
                openingActions.removeAll()
                for action in actions { action() }
            }
            if completeDocument {
                let actions = completeActions
                completeActions.removeAll()
                for action in actions { action() }
            } else {
                let nearTop = !following && !draggingScroller && !historyHeightOwed && readingTop <= clip.bounds.height
                if hasPendingDocumentCommand || pendingReveal != nil || shown.blocks.isEmpty || nearTop { requestEarlier() }
            }
            model.waitingForCompleteDocument = hasPendingDocumentCommand || pendingReveal != nil
        }
        didMove()
    }


    func changeContainerWidth(_ width: CGFloat, _ change: () -> Void) {
        let live = scrollView.inLiveResize
        if width.rounded() != containerWidth.rounded() { forgetFits() }
        let band = viewportBand(wide: !live)
        keepingPlace(editStart: lengths.count, removed: 0, inserted: 0) {
            change()
            containerWidth = width
            attachments.follow(columnWidth: replyWidth)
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
        guard readerRequested else { return }
        if widthRestyleOwed, !scrollView.inLiveResize { return settleWidth() }
        guard Double(scale) != lastGeometry?.scale else { return }
        let next = geometry
        guard next.viewportHeight.isFinite, next.viewportHeight > 0 else { return }
        lastGeometry = next
        send(.resizeTranscriptReader(next))
    }

    private func setInsets(top: CGFloat, bottom: CGFloat) {
        let insets = scrollView.contentInsets
        guard insets.top != top || insets.bottom != bottom else { return }
        keepingPlace(editStart: lengths.count, removed: 0, inserted: 0) {
            scrollView.contentInsets = NSEdgeInsets(top: top, left: 0, bottom: bottom, right: 0)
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

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        guard let group = TranscriptFoldLink.group(link) else { return false }
        setFold(group, open: !folds.openFolds.contains(group))
        return true
    }

    override func foldWillToggle(rows: [String], open: Bool) {
        send(.setTranscriptFold(reader: readerID, rows: rows, expanded: open))
    }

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
