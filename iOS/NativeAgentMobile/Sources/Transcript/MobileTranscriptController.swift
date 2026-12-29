import CoreGraphics
import ObjectiveC
import Foundation
import NativeAgentShared
import Observation
import QuartzCore
import SwiftUI
import UIKit
// Blueprint: | `MobileTranscriptController.swift` | The phone transcript’s text view, scroll and layout, standing on the foot below it and gliding to a kept end, press submissions, live growth, first paint, VoiceOver and action links |

@MainActor
final class MobileTranscriptController: TranscriptReaderCore, UITextViewDelegate, UIGestureRecognizerDelegate {
    static let maxLagBytes = 4_800

    let textView: MobileTranscriptTextView
    let attachments = TranscriptAttachments()
    private(set) weak var handle: MobileTranscriptHandle?
    private(set) var actions = MobileTranscriptActions()

    private(set) var sessionKey: String?
    private let owner = MobileTranscriptPress.shared
    private var paintedVersion = 0
    private(set) var readMarks: [String: TranscriptReadMark] = [:]
    var isPainted: Bool { !isApplyingStep && version > 0 && paintedVersion == version }
    private var mounted = true
    private var pendingInput: MobileTranscriptInput?
    private var pendingLive: (id: UUID, text: String)?
    private var requestedInput: MobileTranscriptInput?
    private var inputTask: Task<Void, Never>?
    private var geometryTask: Task<Void, Never>?
    private var lastGeometry: TranscriptReaderGeometry?
    var messages: [String: ChatMessage] { data.messages }
    private(set) var lastAssistantID: String?
    var data = TranscriptAttachmentData(messages: [:], asked: [:], inbox: .init())
    private(set) var stands: TranscriptStands?
    var rowWindow = RowWindow()
    private var historyOwed = false
    private var issue: String?
    private var historyTask: Task<Void, Never>?

    private var containerWidth: CGFloat = 0
    private var footHeight: CGFloat = 0
    private var reduceMotion = false
    private var viewportSize = CGSize.zero
    private var scrollingToEnd = false
    private var landingOnLatest = false
    private var openingStarted: CFTimeInterval?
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
                                                foldFollowsEnd: false, copySkipsEmptyParagraphs: true,
                                                arrival: TranscriptArrival(due: 0.5...1.5, frames: 60)))
        configureView()
        attachments.sizesChanged = { [weak self] in self?.relayoutAttachments($0, relaid: $1) }
        attachments.look = { [weak self] in self?.handle?.tableLooks[$0] ?? TableLook() }
        attachments.readingTop = { [weak self] in self?.readingTop ?? 0 }
        attachments.growthBegins = { [weak self] in self?.growthBegins() ?? false }
        ConversationShelf.shared.grew = { [weak self] in self?.grow($1, to: $2, in: $0) }
    }

    private func configureView() {
        textView.controller = self
        textView.accessibilityCustomActionsBlock = { [weak self] in self?.replyActions() }
        textView.delegate = self
        textView.semanticContentAttribute = TranscriptDirection.rightToLeft ? .forceRightToLeft : .forceLeftToRight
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
        rowWindow.cancel()
        NotificationCenter.default.removeObserver(self)
        releasePressReader()
        historyTask?.cancel()
        stopLink()
        stopGrowth()
        attachments.forget(Set(shown.blocks.map(\.id)))
        if handle?.controller === self {
            handle?.controller = nil
            handle?.isAtEnd = true
        }
    }


    func update(_ input: MobileTranscriptInput, width: CGFloat, bottomInset: CGFloat, environment: EnvironmentValues,
                actions: MobileTranscriptActions, handle: MobileTranscriptHandle) {
        self.actions = actions
        attachments.actions = actions
        attachments.environment.follow(environment)
        reduceMotion = environment.accessibilityReduceMotion
        if self.handle !== handle {
            if self.handle?.controller === self { self.handle?.controller = nil }
            self.handle = handle
            handle.controller = self
        }
        if input.sessionKey != sessionKey { resetSession(input.sessionKey) }

        setWidth(width)
        if attachments.columnWidth != containerWidth { attachments.update(data, columnWidth: containerWidth) }
        if input != requestedInput {
            announceOwnStates(input, after: requestedInput)
            requestedInput = input
            pendingInput = input
            pendingLive = nil
        }
        submitInput()
        footHeight = bottomInset
        if bottomInset > textView.contentInset.bottom || !awaitsSent { standOnFoot() }
        if pendingOpen { open() }
    }

    private func grow(_ answer: UUID, to words: String, in session: String) {
        guard session == sessionKey, var input = requestedInput,
              let index = input.messages.lastIndex(where: { $0.id == answer }) else { return }
        input.messages[index].text = words
        requestedInput = input
        if pendingInput != nil || input.liveMessageID != answer { pendingInput = input } else { pendingLive = (answer, words) }
        submitInput()
    }

    private func announceOwnStates(_ input: MobileTranscriptInput, after previous: MobileTranscriptInput?) {
        guard UIAccessibility.isVoiceOverRunning, !input.ownStates.isEmpty, let previous, previous.sessionKey == input.sessionKey else { return }
        let changed: [String] = input.messages.compactMap { message in
            guard let state = input.ownStates[message.id], previous.ownStates[message.id] != state else { return nil }
            if case .carrying = state, case .carrying? = previous.ownStates[message.id] { return nil }
            return state.line.trimmedNonEmpty
        }
        Self.announce(changed.joined(separator: ". "))
    }

    static func announce(_ line: String) {
        guard UIAccessibility.isVoiceOverRunning, !line.isEmpty else { return }
        UIAccessibility.post(notification: .announcement,
                             argument: NSAttributedString(string: line, attributes: [.accessibilitySpeechQueueAnnouncement: true]))
    }

    private func submitInput() {
        guard mounted, let environment = attachments.environment.values, containerWidth > 0, textView.bounds.height > 0 else { return }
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
            if opening, let opened = geometryTask {
                follow { version in
                    await opened.value
                    return await press.next(reader: id, after: version)
                }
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
                    guard row == self.rowWindow.tailRow, await press.live(reader: id, rowID: row, text: live.text) else {
                        self.pendingLive = nil
                        if self.pendingInput == nil { self.pendingInput = self.requestedInput }
                        continue
                    }
                    continue
                }
                self.pendingInput = nil
                guard let opening = self.rowWindow.open(geometry) else {
                    self.handle?.issue = "The transcript viewport has an invalid height. Resize the conversation."
                    break
                }
                let prepared = await MobileTranscriptPreparation.prepare(next, openingParagraphs: opening, rowLimit: self.rowWindow.limit,
                                                                         holding: self.rowWindow.heldIDs)
                guard !Task.isCancelled, self.mounted, self.readerID == id else { break }
                await self.geometryTask?.value
                guard !Task.isCancelled, self.mounted, self.readerID == id else { break }
                self.lastAssistantID = prepared.lastAssistantID
                self.data = prepared.attachments
                self.rowWindow.tailRow = prepared.tailRow
                self.stands = prepared.stands
                self.handle?.stands(prepared.stands)
                self.rowWindow.hold(prepared)
                self.attachments.update(self.data, columnWidth: self.containerWidth)
                self.log("press.submit reader=%@ groups=%ld", id.uuidString, prepared.input.groups.count)
                var input = prepared.input
                if self.pendingOpen, let handle = self.handle, handle.owesStanding, handle.sought == nil,
                   case .line(let since, let marker, let host) = prepared.stands, let answer = since.first,
                   handle.isStanding(at: since, in: input.session) {
                    input.openingAt = host
                    input.openingLine = (marker, answer)
                }
                await press.update(reader: id, input: input)
                guard !Task.isCancelled, self.mounted, self.readerID == id else { break }
                self.settleStanding()
            }
            guard let self, self.readerID == id else { return }
            self.inputTask = nil
        }
    }

    private func requestEarlier() {
        guard mounted, issue == nil, rowWindow.canExtend,
              shown.blocks.isEmpty || (!pendingOpen && readingTop <= textView.bounds.height) else { return }
        rowWindow.extend()
        resubmit()
    }

    func pageContains(_ id: String) -> Bool {
        requestedInput?.messages.contains { $0.id.uuidString == id } == true
    }

    func resubmit() {
        if pendingInput == nil { pendingInput = requestedInput }
        pendingLive = nil
        submitInput()
    }

    private func releasePressReader() {
        stopFollowing()
        let task = inputTask, geometry = geometryTask, id = readerID, owner = self.owner
        task?.cancel()
        Task {
            await task?.value
            await geometry?.value
            await owner.close(id)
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
        landingOnLatest = false
        rowWindow = RowWindow()
        stands = nil
        issue = nil
        historyOwed = false
        layoutOffset = nil
        readerID = UUID()
        paintedVersion = 0
        readMarks = [:]
        openingStarted = PhoneLaunch.hasPainted ? CACurrentMediaTime() : nil
        sessionKey = key
        owner.opened(key)
        firstPaintOwed = true
        clearDocument()
        pendingOpen = true
        following = true
        grown = false
        handle?.issue = nil
    }

    override func nextFrame() async { await owner.frames.next() }
    override var isCurrentReader: Bool { mounted }

    private func setWidth(_ width: CGFloat) {
        guard width > 0 else { return }
        let column = max(1, min(NativeAgentSpacing.chatRoomWidth, width - 2 * NativeAgentSpacing.pageInset))
        let side = floor((width - column) / 2)
        let inset = UIEdgeInsets(top: TranscriptMetrics.documentInset, left: side, bottom: TranscriptMetrics.documentInset, right: side)
        guard column != containerWidth || textView.textContainerInset != inset else { return }
        forgetFits()
        keepingPlace(editStart: lengths.count, removed: 0, inserted: 0) {
            textView.textContainerInset = inset
            textView.textContainer.size = CGSize(width: column, height: .greatestFiniteMagnitude)
        }
        containerWidth = column
    }


    override var readingTop: CGFloat { textView.contentOffset.y + textView.contentInset.top }
    var readingBottom: CGFloat { textView.contentOffset.y + textView.bounds.height - textView.contentInset.bottom }
    private var maxOffsetY: CGFloat {
        max(-textView.contentInset.top, textView.contentSize.height + textView.contentInset.bottom - textView.bounds.height)
    }
    var readerHolds: Bool { textView.isDragging || textView.isDecelerating || textView.isScrollAnimating }
    override var reachesEnd: Bool? {
        if requestedInput?.hasNewer == true { return false }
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

    private func stand(atOffsetY y: CGFloat) {
        scroll(toOffsetY: stop(at: y + textView.contentInset.top) - textView.contentInset.top)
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
            stand(atOffsetY: maxOffsetY)
            layViewport()
            guard let laidOutEnd = lastLaidOutFragmentFrame() else { return }
            let residual = documentEnd(laidOutEnd) - readingBottom
            if abs(residual) > 0.5 {
                stand(atOffsetY: textView.contentOffset.y + residual)
                layViewport()
            }
        }
    }

    private func layViewport() {
        UIView.performWithoutAnimation { layout.textViewportLayoutController.layoutViewport() }
    }

    override var glides: Bool { !reduceMotion && !readerHolds && UIView.inheritedAnimationDuration == 0 && isSeen }

    override func glide(_ distance: CGFloat) {
        guard abs(distance) > 0.5 else { return }
        let glide = CASpringAnimation(perceptualDuration: NativeAgentMotion.springDuration, bounce: 0)
        glide.keyPath = "bounds.origin.y"
        glide.isAdditive = true
        glide.fromValue = -min(max(distance, -textView.drawnAbove), textView.drawnAbove)
        glide.toValue = 0
        textView.layer.add(glide, forKey: nil)
    }

    override var textOrigin: CGPoint { CGPoint(x: textView.textContainerInset.left, y: textView.textContainerInset.top) }
    override var holdsScroll: Bool { readerHolds || super.holdsScroll }
    override var holdsAnswers: Bool { PhoneRoom.shared.composer?.isFocused != true }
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
        guard layoutOffset != nil || historyOwed, historyTask == nil else { return }
        historyTask = Task { [weak self, frames = owner.frames] in
            repeat { await frames.next() } while self?.layHistorySlice() == true
            self?.historyTask = nil
        }
    }

    private func layHistorySlice() -> Bool {
        guard mounted else { return false }
        guard layoutOffset != nil else {
            if historyOwed {
                historyOwed = false
                keepingPlace(editStart: lengths.count, removed: 0, inserted: 0) { sizeToEnd() }
            }
            return layoutOffset != nil || historyOwed
        }
        keepingPlace(editStart: lengths.count, removed: 0, inserted: 0) {
            refitViewport()
            advanceDocumentLayout()
        }
        return layoutOffset != nil || historyOwed
    }

    private func sizeToEnd() {
        guard let last = lastLaidOutFragmentFrame(ensuringLayout: true) else { return }
        let needed = ceil(documentEnd(last))
        if textView.contentSize.height < needed { textView.contentSize = CGSize(width: textView.contentSize.width, height: needed) }
    }

    override func landAtEnd() {
        grown = false
        scrollToEnd()
    }

    override func open() {
        guard pendingOpen, !shown.blocks.isEmpty, textView.bounds.height > 0, containerWidth > 0 else { return }
        pendingOpen = false
        if !standWhereRead() {
            following = true
            landAtEnd()
        }
        didMove()
        placeHostedViews()
        goToSought()
    }

    func didLayout() {
        if pendingOpen { open() }
        goToSought()
        let size = textView.bounds.size
        if size != viewportSize {
            viewportSize = size
            followAgain()
            if following, !pendingOpen, !holdsScroll { scrollToEnd() }
            didMove()
            submitInput()
        }
        placeHostedViews()
    }

    func didDraw() {
        guard mounted, !pendingOpen, version > 0 else { return }
        guard paintedVersion != version else { return reportRead() }
        paintedVersion = version
        if firstPaintOwed {
            firstPaintOwed = false
            PhoneLaunch.hasPainted = true
            let elapsed = openingStarted.map { (CACurrentMediaTime() - $0) * 1_000 } ?? PhoneLaunch.elapsed * 1_000
            log("first.paint reader=%@ version=%ld blocks=%ld from=%@ elapsed_ms=%.1f", readerID.uuidString, version,
                shown.blocks.count, openingStarted == nil ? "launch" : "switch", elapsed)
        }
        visibilityChanged()
        openingStands()
    }

    func documentResized() {
        guard following, !pendingOpen, !scrollingToEnd, !holdsScroll, reachesEnd != true else { return }
        scrollToEnd()
        placeHostedViews()
        didMove()
    }

    override func didSettle() { didMove(engaged: false) }

    func didMove(engaged: Bool, through bottom: CGFloat? = nil) {
        if let handle, handle.isAtEnd != atEnd { handle.isAtEnd = atEnd }
        reportRead(engaged: engaged, through: bottom)
    }


    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        readyPictures()
        guard !selfMoving else { return }
        releaseLayoutPlace()
        requestEarlier()
        requestPage()
    }

    private func requestPage() {
        guard !pendingOpen, documentComplete, readerHolds, isSeen, handle?.sought == nil, let sessionKey,
              let input = requestedInput, !input.isLoadingHistory else { return }
        let margin = textView.bounds.height
        if input.canLoadOlder, readingTop <= margin {
            actions.extend(sessionKey, true)
        } else if input.hasNewer, maxOffsetY - textView.contentOffset.y <= margin {
            actions.extend(sessionKey, false)
        }
    }

    func cancelDestination() {
        rowWindow.destination = nil
        landingOnLatest = false
    }

    func readerTookOver() {
        invalidateSight()
        handle?.endSeek()
        handle?.owesStanding = false
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        readerTookOver()
        grown = false
        answer = nil
        releaseLayoutPlace()
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { readerRested() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        readerRested()
    }

    func scrollViewDidScrollToTop(_ scrollView: UIScrollView) {
        readerTookOver()
        readerRested()
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        if !selfMoving { readerRested() }
    }

    func readerScrolled() {
        guard !selfMoving, !pendingOpen, !isApplyingStep else { return }
        readerTookOver()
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
        let frame = (element as? NSObject).flatMap { item in
            textView.window.map { textView.convert(item.accessibilityFrame, from: $0.screen.coordinateSpace) }
        }
        readerRested(through: frame?.maxY)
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

    private func readerRested(through bottom: CGFloat? = nil) {
        answer = nil
        guard !pendingOpen, let reached = reachesEnd else { return }
        following = reached
        handle?.owesStanding = false
        didMove(engaged: true, through: bottom)
    }


    override func attachment(blockID: String, ref: TranscriptAttachmentRef, role: String) -> NSTextAttachment {
        attachments.attachment(blockID: blockID, ref: ref, role: role)
    }

    override func growAttachments(_ progress: (CFTimeInterval) -> CGFloat) -> Bool { attachments.grow(progress) }
    override func growthEased(since start: CFTimeInterval) -> CGFloat { NativeAgentMotion.eased(since: start) }
    override var turning: (blockID: String, byTop: Bool)? { attachments.turning.map { ($0.blockID, $0.byTop) } }
    override func forgetAttachments(_ blockIDs: Set<String>) { attachments.forget(blockIDs) }
    override func placeHosted(_ frames: [String: CGRect], quotes: [String: QuoteHeader]) {
        attachments.place(frames, in: textView)
        placeQuotes(quotes, in: textView)
        placeEdges(in: textView)
    }

    override var takesChange: Bool { sessionKey != nil && !ChatSample.isOn }
    override func askAboutChange(_ held: InHand) {
        guard let sessionKey else { return }
        var checked = held
        checked.session = sessionKey
        PhoneRoom.shared.ask(.about(checked))
    }

    override func copyQuote(_ text: String) {
        UIPasteboard.general.string = text
        SystemToastCenter.shared.push(success: "Copied")
    }

    override func didReveal(row: String) {
        let id = readerID, press = owner.press
        Task { await press.revealed(reader: id, rowID: row) }
    }

    override func pressIssue(_ issue: String?) {
        self.issue = issue
        handle?.issue = issue
    }

    override func didTake(_ step: TranscriptPressStep) {
        readMarks = step.readMarks
        rowWindow.take(step)
        log("press.apply reader=%@ version=%ld edits=%ld blocks=%ld", readerID.uuidString, step.version, step.edits.count, shown.blocks.count)
    }

    override func didLay(_ step: TranscriptPressStep) {
        textView.setNeedsDisplay()
        standOnFoot()
        guard step.issue == nil else { rowWindow.cancel(); return }
        if landingOnLatest, printedRows != nil || documentComplete, requestedInput?.hasNewer == false,
           let last = requestedInput?.messages.last, knowsMessage(last.id.uuidString) {
            landingOnLatest = false
            if handle?.sought == nil { goToLatest() }
        }
        settleCommands()
        if handle?.owesStanding == true { settleStanding() }
        requestEarlier()
    }

    override func stepFailed(issue: String, cause: String) {
        standOnFoot()
        rowWindow.cancel()
        pressIssue(issue)
        log("press.rejected reader=%@ cause=%@", readerID.uuidString, cause, level: .error)
    }


    private var awaitsSent: Bool {
        guard following, !pendingOpen, let sent = requestedInput?.messages.last(where: { $0.role == .user }) else { return false }
        return !knowsMessage(sent.id.uuidString)
    }

    private func standOnFoot() {
        guard textView.contentInset.bottom != footHeight else { return }
        keepingPlace(editStart: lengths.count, removed: 0, inserted: 0) {
            textView.contentInset.bottom = footHeight
            textView.verticalScrollIndicatorInsets.bottom = footHeight
        }
    }


    override var revealsAtOnce: Bool { reduceMotion || textView.window == nil }

    override func displayLink(target: Any, selector: Selector) -> CADisplayLink? { CADisplayLink(target: target, selector: selector) }

    override var isSeen: Bool {
        guard mounted, let window = textView.window, window.windowScene?.activationState == .foregroundActive,
              !textView.isHidden, window.rootViewController?.presentedViewController == nil else { return false }
        return handle?.uncovered == true
    }

    override var revealBottom: CGFloat? { isSeen ? readingBottom : nil }

    func visibilityChanged() {
        guard isSeen else {
            invalidateSight()
            rowWindow.cancelSelection()
            return finishReveal()
        }
        goToSought()
        reportRead()
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
        if !isApplyingStep, !selfMoving { rowWindow.cancelSelection() }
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
        case .hand(let message): goToHand(of: message)
        case .place(let link): actions.openPlace(link)
        case .olderHistory: actions.extend(actions.conversation, true)
        case .sendNow(let id): actions.sendNow(id)
        case .retrySend(let id): actions.retrySend(id)
        case .open(let place): actions.openPlace(place)
        }
    }


    func goToLatest() {
        cancelDestination()
        rowWindow.cancelSelection()
        following = true
        answer = nil
        if requestedInput?.hasNewer == true {
            rowWindow.latest()
            landingOnLatest = true
            return
        }
        if pendingOpen || printedRows == nil && !documentComplete {
            landingOnLatest = true
            if pendingOpen { return }
        }
        landAtEnd()
        didMove(engaged: true)
    }

    @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
        reportRead(engaged: true)
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        !attachments.hosts(touch.view) && !(quoteButtons + edgeViews).contains { touch.view?.isDescendant(of: $0) == true }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }
}
