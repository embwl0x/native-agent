import CoreGraphics
import ObjectiveC
import Foundation
import NativeAgentShared
import Observation
import QuartzCore
import SwiftUI
import UIKit
// Blueprint: | `MobileTranscriptController.swift` | The phone's glass on the Shared reader core: text view and scroll, press calls, the window of latest rows it holds and grows as the reader nears the top, earlier rows laid out with the reader's place held, and action links; own-message state changes spoken to VoiceOver |

@MainActor
final class MobileTranscriptController: TranscriptReaderCore, UITextViewDelegate, UIGestureRecognizerDelegate {
    static let maxLagBytes = 4_800
    static let windowRows = 64

    let textView: MobileTranscriptTextView
    let attachments = TranscriptAttachments()
    private weak var handle: MobileTranscriptHandle?
    private(set) var actions = MobileTranscriptActions()
    private var environment: EnvironmentValues?

    private(set) var sessionKey: String?
    private let owner = MobileTranscriptPress.shared
    private var paintedScript: UUID?
    private var mounted = true
    private var pendingInput: MobileTranscriptInput?
    private var pendingLive: (id: UUID, text: String)?
    private var requestedInput: MobileTranscriptInput?
    private var inputTask: Task<Void, Never>?
    private var geometryTask: Task<Void, Never>?
    private var lastGeometry: TranscriptReaderGeometry?
    private(set) var messages: [String: ChatMessage] = [:]
    private(set) var lastAssistantID: String?
    private var data = TranscriptAttachmentData(messages: [:], asked: [:], inbox: [:])
    private var tailRow: String?
    private var rowStep = 0
    private var rowLimit = 0
    private var heldIDs: Set<String> = []
    private var heldRows = 0
    private var printedRows: Int?
    private var documentComplete = false
    private var completeActions: [@MainActor () -> Void] = []
    private var historyOwed = false
    private var wholeRequested = false
    private var republishOwed = false
    private var issue: String?
    private var layoutPassOwed = false

    private var containerWidth: CGFloat = 0
    private var reduceMotion = false
    private var viewportSize = CGSize.zero
    private var scrollingToEnd = false
    private var openingStarted = CACurrentMediaTime()
    private var firstPaintOwed = true
    private let log = ModuleLog(category: "MobileTranscriptDocument")

    init() {
        let content = NSTextContentStorage()
        let layout = NSTextLayoutManager()
        content.addTextLayoutManager(layout)
        let container = NSTextContainer(size: .zero)
        layout.textContainer = container
        let text = MobileTranscriptTextView(frame: .zero, textContainer: container)
        textView = text
        super.init(content: content, layout: layout, storage: text.textStorage,
                   folds: TranscriptLayoutDelegate(user: TranscriptUserFragment.init(textElement:range:),
                                                   code: TranscriptCodeFragment.init(textElement:range:)),
                   rules: TranscriptReaderRules(maxLagBytes: MobileTranscriptController.maxLagBytes,
                                                foldFollowsEnd: false, copySkipsEmptyParagraphs: true))
        configureView()
        attachments.sizesChanged = { [weak self] in self?.relayoutAttachments($0) }
    }

    private func configureView() {
        textView.controller = self
        textView.delegate = self
        textView.isEditable = false
        textView.isSelectable = true
        textView.dataDetectorTypes = []
        textView.backgroundColor = .clear
        textView.linkTextAttributes = [:]
        textView.adjustsFontForContentSizeCategory = false
        textView.alwaysBounceVertical = true
        textView.showsHorizontalScrollIndicator = false
        textView.keyboardDismissMode = .interactive
        textView.bottomEdgeEffect.style = .soft
        textView.contentInsetAdjustmentBehavior = .never
        textView.textContainerInset = UIEdgeInsets(top: TranscriptMetrics.documentInset, left: 0, bottom: TranscriptMetrics.documentInset,
                                                   right: 0)
        textView.textContainer.widthTracksTextView = false
        textView.textContainer.heightTracksTextView = false
        textView.textContainer.lineFragmentPadding = 0
        content.delegate = folds
        layout.delegate = folds

        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        textView.addGestureRecognizer(tap)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(accessibilityFocusMoved(_:)),
            name: UIAccessibility.elementFocusedNotification,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    func dismantle() {
        mounted = false
        NotificationCenter.default.removeObserver(self)
        releaseFeedSelection()
        releasePressReader()
        stopLink()
        attachments.forget(Set(shown.blocks.map(\.id)))
        if handle?.controller === self {
            handle?.controller = nil
            handle?.isAtEnd = true
            handle?.isPreparing = false
        }
    }


    func update(_ input: MobileTranscriptInput, width: CGFloat, bottomInset: CGFloat, environment: EnvironmentValues,
                actions: MobileTranscriptActions, handle: MobileTranscriptHandle) {
        self.actions = actions
        self.environment = environment
        reduceMotion = environment.accessibilityReduceMotion
        if self.handle !== handle {
            if self.handle?.controller === self { self.handle?.controller = nil }
            self.handle = handle
            handle.controller = self
        }
        if input.sessionKey != sessionKey { resetSession(input.sessionKey) }

        setWidth(width)
        attachments.update(data, environment: environment, actions: actions, columnWidth: containerWidth)
        if let previous = requestedInput, let live = Self.liveText(input, after: previous) {
            requestedInput = input
            if pendingInput != nil { pendingInput = input } else { pendingLive = live }
        } else if input != requestedInput {
            announceOwnStates(input, after: requestedInput)
            requestedInput = input
            pendingInput = input
            pendingLive = nil
        }
        submitInput()
        setBottomInset(bottomInset)
        if pendingOpen { open() }
    }

    private static func liveText(_ input: MobileTranscriptInput, after previous: MobileTranscriptInput) -> (id: UUID, text: String)? {
        guard let id = input.liveMessageID, previous.liveMessageID == id, input.messages.count == previous.messages.count,
              let index = input.messages.lastIndex(where: { $0.id == id }) else { return nil }
        let message = input.messages[index]
        var was = previous.messages[index]
        let words = { (text: String) in TranscriptGrouping.readableText(text).contains { !$0.isWhitespace } }
        guard message.text != was.text, words(message.text) == words(was.text), input.ownStates[id] == nil,
              !input.expired.contains(id), !message.textExtent.isExcerpt, message.isStreaming || input.retries[id] == nil else { return nil }
        was.text = message.text
        guard was == message, input.messages[..<index] == previous.messages[..<index],
              input.messages[(index + 1)...] == previous.messages[(index + 1)...] else { return nil }
        var rest = input
        rest.messages = previous.messages
        return rest == previous ? (id, message.text) : nil
    }

    private func announceOwnStates(_ input: MobileTranscriptInput, after previous: MobileTranscriptInput?) {
        guard UIAccessibility.isVoiceOverRunning, !input.ownStates.isEmpty, let previous, previous.sessionKey == input.sessionKey else { return }
        let changed: [String] = input.messages.compactMap { message in
            guard let state = input.ownStates[message.id], previous.ownStates[message.id] != state else { return nil }
            return state.line
        }
        guard let line = changed.last else { return }
        UIAccessibility.post(notification: .announcement,
                             argument: NSAttributedString(string: line, attributes: [.accessibilitySpeechQueueAnnouncement: true]))
    }

    private func submitInput() {
        guard mounted, let environment, containerWidth > 0, textView.bounds.height > 0 else { return }
        let id = readerID, press = owner.press
        let category = UIContentSizeCategory(environment.dynamicTypeSize)
        let traits = UITraitCollection(preferredContentSizeCategory: category)
        let scale = Double(UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits).pointSize)
        let geometry = TranscriptReaderGeometry(reader: id, width: Double(containerWidth), scale: scale,
            viewportHeight: Double(textView.bounds.height), viewport: viewportBlocks())
        if lastGeometry != geometry {
            let opening = lastGeometry == nil
            lastGeometry = geometry
            let previous = geometryTask, name = category.rawValue
            let render: TranscriptPress<MobileTranscriptRow>.RenderParagraph = { block, width, _, day in
                try MobileTranscriptPreparation.paragraph(block, renderer: TranscriptRenderer(width: CGFloat(width), look: .phone(category: name)),
                                                          day: day)
            }
            geometryTask = Task {
                await previous?.value
                if opening { await press.openReader(geometry, render: render) }
                else { await press.resize(geometry, render: render) }
            }
        }
        guard inputTask == nil, pendingInput != nil || pendingLive != nil else { return }
        inputTask = Task { [weak self] in
            while !Task.isCancelled, let self, self.mounted, self.readerID == id, let geometry = self.lastGeometry {
                guard let next = self.pendingInput else {
                    guard let live = self.pendingLive else { break }
                    self.pendingLive = nil
                    await self.geometryTask?.value
                    guard !Task.isCancelled, self.mounted, self.readerID == id else { break }
                    let row = live.id.uuidString
                    guard row == self.tailRow, await press.live(reader: id, rowID: row, text: live.text) else {
                        self.pendingLive = nil
                        if self.pendingInput == nil { self.pendingInput = self.requestedInput }
                        continue
                    }
                    continue
                }
                self.pendingInput = nil
                guard let count = Int(exactly: ceil(geometry.viewportHeight / max(1, geometry.scale))) else {
                    self.handle?.issue = "The transcript viewport has an invalid height. Resize the conversation."
                    break
                }
                let opening = max(1, count)
                if self.rowStep == 0 {
                    self.rowStep = max(Self.windowRows, opening)
                    self.rowLimit = self.rowStep
                }
                let prepared = await MobileTranscriptPreparation.prepare(next, openingParagraphs: opening, rowLimit: self.rowLimit,
                                                                         holding: self.heldIDs)
                guard !Task.isCancelled, self.mounted, self.readerID == id else { break }
                await self.geometryTask?.value
                guard !Task.isCancelled, self.mounted, self.readerID == id else { break }
                self.messages = prepared.messages
                self.lastAssistantID = prepared.lastAssistantID
                self.data = prepared.attachments
                self.tailRow = prepared.tailRow
                self.heldIDs = prepared.held
                self.heldRows = prepared.heldRows
                if let environment = self.environment {
                    self.attachments.update(self.data, environment: environment, actions: self.actions, columnWidth: self.containerWidth)
                }
                self.log("press.submit reader=%@ groups=%ld", id.uuidString, prepared.input.groups.count)
                await press.update(reader: id, input: prepared.input)
            }
            guard let self, self.readerID == id else { return }
            self.inputTask = nil
        }
    }

    private func requestEarlier() {
        guard mounted, issue == nil, !documentComplete, printedRows == rowLimit, rowStep > 0,
              shown.blocks.isEmpty || (!pendingOpen && readingTop <= textView.bounds.height) else { return }
        let held = max(rowLimit, heldRows)
        rowLimit = held + min(Int.max - held, rowStep)
        resubmit()
    }

    var hasPendingDocumentCommand: Bool { !completeActions.isEmpty }

    func withWholeDocument(_ action: @escaping @MainActor () -> Void) {
        guard !documentComplete else { action(); return }
        completeActions.append(action)
        guard !wholeRequested, rowStep > 0 else { return }
        wholeRequested = true
        rowLimit = Int.max
        resubmit()
    }

    private func resubmit() {
        if pendingInput == nil { pendingInput = requestedInput }
        pendingLive = nil
        submitInput()
    }

    private func releasePressReader() {
        let task = inputTask, geometry = geometryTask, id = readerID, press = owner.press
        task?.cancel()
        Task {
            await task?.value
            await geometry?.value
            await press.remove(reader: id)
        }
        inputTask = nil
        geometryTask = nil
        lastGeometry = nil
        pendingInput = nil
        pendingLive = nil
    }

    private func resetSession(_ key: String) {
        releasePressReader()
        requestedInput = nil
        tailRow = nil
        rowStep = 0
        rowLimit = 0
        heldIDs = []
        heldRows = 0
        printedRows = nil
        documentComplete = false
        completeActions = []
        wholeRequested = false
        republishOwed = false
        issue = nil
        historyOwed = false
        layoutOffset = nil
        readerID = UUID()
        appliedScript = nil
        paintedScript = nil
        sessionKey = key
        openingStarted = CACurrentMediaTime()
        firstPaintOwed = true
        clearDocument()
        pendingOpen = true
        following = true
        handle?.issue = nil
        handle?.isPreparing = true
        observeFeed()
    }

    override var feed: FaceFeed? { owner.face }
    override var feedSession: String? { sessionKey }
    override var isCurrentReader: Bool { mounted }

    private func setWidth(_ width: CGFloat) {
        guard width > 0 else { return }
        let column = max(1, min(NativeAgentSpacing.chatRoomWidth, width - 2 * NativeAgentSpacing.pageInset))
        let side = floor((width - column) / 2)
        let inset = UIEdgeInsets(top: TranscriptMetrics.documentInset, left: side, bottom: TranscriptMetrics.documentInset, right: side)
        guard column != containerWidth || textView.textContainerInset != inset else { return }
        keepingPlace(editStart: lengths.count, removed: 0, inserted: 0) {
            textView.textContainerInset = inset
            textView.textContainer.size = CGSize(width: column, height: .greatestFiniteMagnitude)
        }
        containerWidth = column
    }


    override var readingTop: CGFloat { textView.contentOffset.y + textView.contentInset.top }
    private var readingBottom: CGFloat { textView.contentOffset.y + textView.bounds.height - textView.contentInset.bottom }
    private var maxOffsetY: CGFloat {
        max(-textView.contentInset.top, textView.contentSize.height + textView.contentInset.bottom - textView.bounds.height)
    }
    private var readerHolds: Bool { textView.isDragging || textView.isDecelerating || textView.isScrollAnimating }
    override var reachesEnd: Bool? {
        if shown.blocks.isEmpty { return true }
        guard textView.bounds.height > 0 else { return nil }
        if let last = lastLaidOutFragmentFrame() {
            return documentEnd(last) - readingBottom <= 1
        }
        guard textView.contentSize.height - readingBottom <= 1 else { return false }
        if let viewport = layout.textViewportLayoutController.viewportRange,
           content.offset(from: viewport.endLocation, to: content.documentRange.endLocation) > 0 {
            return false
        }
        return true
    }

    private func lastLaidOutFragmentFrame(ensuringLayout: Bool = false) -> CGRect? {
        var frame: CGRect?
        let options: NSTextLayoutFragment.EnumerationOptions = ensuringLayout ? [.reverse, .ensuresLayout] : [.reverse]
        _ = layout.enumerateTextLayoutFragments(from: content.documentRange.endLocation, options: options) { fragment in
            if fragment.state == .layoutAvailable { frame = fragment.layoutFragmentFrame }
            return false
        }
        return frame
    }

    private func scroll(toOffsetY y: CGFloat) {
        let clamped = min(max(y, -textView.contentInset.top), maxOffsetY)
        guard textView.contentOffset.y != clamped else { return }
        moving {
            textView.contentOffset = CGPoint(x: textView.contentOffset.x, y: clamped)
        }
    }

    private func documentEnd(_ last: CGRect) -> CGFloat {
        last.maxY + textView.textContainerInset.top + textView.textContainerInset.bottom
    }

    private func scrollToEnd() {
        guard !scrollingToEnd else { return }
        scrollingToEnd = true
        defer { scrollingToEnd = false }
        moving {
            guard let last = lastLaidOutFragmentFrame(ensuringLayout: true) else { return }
            let needed = documentEnd(last)
            if textView.contentSize.height < needed { textView.contentSize = CGSize(width: textView.contentSize.width, height: needed) }
            scroll(toOffsetY: maxOffsetY)
            layout.textViewportLayoutController.layoutViewport()
            guard let laidOutEnd = lastLaidOutFragmentFrame() else { return }
            let residual = documentEnd(laidOutEnd) - readingBottom
            if abs(residual) > 0.5 {
                scroll(toOffsetY: textView.contentOffset.y + residual)
                layout.textViewportLayoutController.layoutViewport()
            }
        }
    }

    override var textOrigin: CGPoint { CGPoint(x: textView.textContainerInset.left, y: textView.textContainerInset.top) }
    override var holdsScroll: Bool { readerHolds }
    override var hasMoreLayout: Bool { historyOwed && layoutOffset != nil }

    override func shiftScroll(by shift: CGFloat) {
        let target = textView.contentOffset.y + shift
        if target > maxOffsetY, historyOwed {
            textView.contentSize = CGSize(width: textView.contentSize.width,
                                          height: ceil(target + textView.bounds.height - textView.contentInset.bottom))
        }
        scroll(toOffsetY: target)
    }

    override func willRestorePlace() { sizeToEnd() }

    override func layOutDocument(fromBlock block: Int) {
        guard let start = starts().indices.contains(block) ? start(block) : starts().last else { return }
        if block == 0, !pendingOpen, readerHolds || !following { historyOwed = true }
        layoutOffset = min(layoutOffset ?? start, start)
        advanceDocumentLayout()
    }

    override func continueDocumentLayout() {
        guard layoutOffset != nil || historyOwed, !layoutPassOwed else { return }
        layoutPassOwed = true
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.mounted else { return }
                self.layoutPassOwed = false
                guard self.layoutOffset != nil else {
                    guard self.historyOwed else { return }
                    self.historyOwed = false
                    self.keepingPlace(editStart: self.lengths.count, removed: 0, inserted: 0) { self.sizeToEnd() }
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

    private func sizeToEnd() {
        guard let last = lastLaidOutFragmentFrame(ensuringLayout: true) else { return }
        let needed = ceil(documentEnd(last))
        if textView.contentSize.height < needed { textView.contentSize = CGSize(width: textView.contentSize.width, height: needed) }
    }

    override func landAtEnd() { scrollToEnd() }

    override func open() {
        guard pendingOpen, !shown.blocks.isEmpty, textView.bounds.height > 0, containerWidth > 0 else { return }
        pendingOpen = false
        scrollToEnd()
        following = true
        didMove()
        placeHostedViews()
    }

    func didLayout() {
        if pendingOpen { open() }
        let size = textView.bounds.size
        if size != viewportSize {
            viewportSize = size
            if following, !pendingOpen, !readerHolds { scrollToEnd() }
            didMove()
            submitInput()
        }
        placeHostedViews()
    }

    func didDraw() {
        guard mounted, !pendingOpen, let script = appliedScript, paintedScript != script else { return }
        paintedScript = script
        if firstPaintOwed {
            firstPaintOwed = false
            log("first.paint reader=%@ script=%@ blocks=%ld elapsed_ms=%.1f", readerID.uuidString, script.uuidString,
                shown.blocks.count, (CACurrentMediaTime() - openingStarted) * 1_000)
        }
        let id = readerID, press = owner.press
        Task { await press.painted(reader: id, script: script) }
    }

    func documentResized() {
        guard following, !pendingOpen, !scrollingToEnd, !readerHolds, reachesEnd != true else { return }
        scrollToEnd()
        placeHostedViews()
        didMove()
    }

    override func didMove() {
        if let handle, handle.isAtEnd != following { handle.isAtEnd = following }
    }


    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !selfMoving else { return }
        releaseLayoutPlace()
        requestEarlier()
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        releaseLayoutPlace()
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { readerRested() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        readerRested()
    }

    func scrollViewDidScrollToTop(_ scrollView: UIScrollView) {
        readerRested()
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        if !selfMoving { readerRested() }
    }

    func readerScrolled() {
        guard !selfMoving, !pendingOpen else { return }
        if textView.isScrollAnimating {
            following = false
            didMove()
        } else if !readerHolds {
            readerRested()
        }
    }

    @objc private func accessibilityFocusMoved(_ notification: Notification) {
        guard !selfMoving, !readerHolds,
              let element = notification.userInfo?[UIAccessibility.focusedElementUserInfoKey],
              containsAccessibilityElement(element) else { return }
        readerRested()
    }

    private func containsAccessibilityElement(_ element: Any) -> Bool {
        var current: Any? = element
        var steps = 0
        while let node = current, steps < 64 {
            steps += 1
            if (node as AnyObject) === textView { return true }
            let next: Any?
            if let view = node as? UIView {
                next = view.superview
            } else if let item = node as? UIAccessibilityElement {
                next = item.accessibilityContainer
            } else {
                return false
            }
            if let next, (next as AnyObject) === (node as AnyObject) { return false }
            current = next
        }
        return false
    }

    private func readerRested() {
        guard !pendingOpen, let reached = reachesEnd else { return }
        following = reached
        didMove()
    }


    override func attachment(blockID: String, ref: TranscriptAttachmentRef, role: String) -> NSTextAttachment {
        attachments.attachment(blockID: blockID, ref: ref, role: role)
    }

    override func forgetAttachments(_ blockIDs: Set<String>) { attachments.forget(blockIDs) }
    override func placeHosted(_ frames: [String: CGRect]) { attachments.place(frames, in: textView) }

    override func acknowledge(_ receipt: TranscriptReaderReceipt) {
        let id = readerID, press = owner.press, republish = republishOwed
        republishOwed = false
        Task {
            switch receipt {
            case .applied(let script):
                _ = await press.applied(reader: id, script: script)
                if republish { await press.rebase(reader: id) }
            case .rejected(let script, _): await press.rejected(reader: id, script: script)
            case .rebase: await press.rebase(reader: id)
            case .revealed(let row): await press.revealed(reader: id, rowID: row)
            }
        }
    }

    override func pressIssue(_ issue: String?) {
        self.issue = issue
        handle?.issue = issue
    }

    override func didAcceptScript(_ packet: TranscriptPressEdits) {
        handle?.isPreparing = false
        documentComplete = packet.complete
        printedRows = packet.pageRows
        republishOwed = shown.blocks.isEmpty && packet.pageRows == nil && !packet.complete
        log("press.apply reader=%@ script=%@ edits=%ld blocks=%ld", readerID.uuidString, packet.id.uuidString,
            packet.edits.count, shown.blocks.count)
    }

    override func didApplyScript(_ packet: TranscriptPressEdits) {
        textView.setNeedsDisplay()
        guard packet.issue == nil else {
            completeActions = []
            wholeRequested = false
            return
        }
        if documentComplete { wholeRequested = false }
        if documentComplete, !completeActions.isEmpty {
            let queued = completeActions
            completeActions = []
            for action in queued { action() }
        }
        requestEarlier()
    }

    override func scriptFailed(issue: String, cause: String) {
        completeActions = []
        wholeRequested = false
        self.issue = issue
        handle?.issue = issue
        handle?.isPreparing = false
        log("press.rejected reader=%@ cause=%@", readerID.uuidString, cause, level: .error)
    }


    private func setBottomInset(_ bottom: CGFloat) {
        guard textView.contentInset.bottom != bottom else { return }
        keepingPlace(editStart: lengths.count, removed: 0, inserted: 0) {
            textView.contentInset.bottom = bottom
            textView.verticalScrollIndicatorInsets.bottom = bottom
        }
    }


    override var revealsAtOnce: Bool { reduceMotion || textView.window == nil }

    override func displayLink(target: Any, selector: Selector) -> CADisplayLink? { CADisplayLink(target: target, selector: selector) }

    override func applyReveal(including previousReveal: [String] = []) {
        let changes = revealChanges(including: previousReveal)
        guard let first = changes.first else { return }
        keepingPlace(editStart: first.position, removed: 0, inserted: 0) {
            splice(changes, coalesced: false)
        }
    }


    func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction) -> UIAction? {
        guard case .link(let url) = textItem.content, let action = TranscriptLink(url) else { return defaultAction }
        return UIAction { [weak self] _ in self?.perform(action) }
    }

    func textView(_ textView: UITextView, menuConfigurationFor textItem: UITextItem,
                  defaultMenu: UIMenu) -> UITextItem.MenuConfiguration? {
        guard case .link(let url) = textItem.content, TranscriptLink(url) != nil else {
            return UITextItem.MenuConfiguration(menu: defaultMenu)
        }
        return nil
    }

    private func perform(_ action: TranscriptLink) {
        switch action {
        case .fold(let group): setFold(group, open: !folds.openFolds.contains(group))
        case .olderHistory: actions.loadOlder()
        case .sendNow(let id): actions.sendNow(id)
        case .wholeMessage(let id): actions.loadWholeMessage(id)
        case .retrySend(let id): actions.retrySend(id)
        }
    }


    func goToLatest() {
        guard !pendingOpen else { return }
        following = true
        scrollToEnd()
        didMove()
    }

    @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        !attachments.hosts(touch.view)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }
}
