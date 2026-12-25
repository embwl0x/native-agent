import CoreFoundation
import CoreGraphics
import ObjectiveC
import Foundation
import Observation
import QuartzCore
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif
// Blueprint: | `TranscriptReaderCore.swift` | TextKit document edits on the stretch a reader holds, the reader's place held by line while the document lays out in timed slices, and by the first text in sight outside a hosted view that changes height, at the end too when a view arrives or changes height in a chat whose new answer is being read, eased or at once (`grown`, until the next words; with no new answer the end is held, so a conversation opens at its newest line; a view that runs past the end leaves the reader not `atEnd`), a table turned to its other look here (`turning`) held by its top while that is in sight and by the words after it when not, brought down only when nothing of it would be left in sight, paced reveal, folds and hosted views; paragraphs fitted to the reader's own width and, on the Mac, given the window's own inks |

@MainActor
open class TranscriptReaderCore: NSObject {
    @MainActor
    public struct Live {
        public let messageID: String
        public var pacer = ChatStreamPacer()
        public var target: String
        public var glyphs: String
        public var cuts: [String: [TranscriptRevealCut]]
        public var revealed = 0
        public var streaming: Bool
    }

    public struct Place: Equatable, Codable, Sendable {
        public internal(set) var block: Int
        public let id: String
        let character: Int
        let offset: CGFloat

        public init(block: Int, id: String, character: Int, offset: CGFloat) {
            (self.block, self.id, self.character, self.offset) = (block, id, character, offset)
        }
    }

    var quoteControls: [String: QuoteControl] = [:]
    public let layout: NSTextLayoutManager
    public let content: NSTextContentStorage
    public let storage: NSTextStorage
    public let folds: TranscriptLayoutDelegate
    public let rules: TranscriptReaderRules

    private var reading: Task<Void, Never>?
    private var ask: (@Sendable (Int) async -> TranscriptPressStep?)?
    public private(set) var version = 0
    public private(set) var isApplyingStep = false
    public private(set) var openingHeld = true
    private(set) var layoutPlace: Place?
    private var seenPlace: Place?
    public var layoutOffset: Int?
    public var readerID = UUID()
    public var pendingOpen = true
    public private(set) var selfMoving = false
    public var following = true
    public var grown = false
    public var answer: String?
    var growthLink: CADisplayLink?
    public private(set) var shown = TranscriptDocument.empty
    public private(set) var lengths: [Int] = []
    private var startsCache: [Int] = []
    public private(set) var index: [String: Int] = [:]
    private(set) var native: [String: NativeParagraph] = [:]
    private var fitted: [String: Int] = [:]
    private var fitWidth = 0
    public private(set) var hiddenLive: Set<String> = []
    public private(set) var live: Live?
    private var revealedRow: String?
    private var link: CADisplayLink?
    var sent: [Sent] = []
    var sentBodies: [String: NativeParagraph] = [:]
    var trails: [String: Trail] = [:]
    var stretch: TranscriptStretch?
    var extent = TranscriptConversationExtent()

    public init(content: NSTextContentStorage, layout: NSTextLayoutManager, storage: NSTextStorage, folds: TranscriptLayoutDelegate,
                rules: TranscriptReaderRules) {
        self.content = content
        self.layout = layout
        self.storage = storage
        self.folds = folds
        self.rules = rules
        stretch = rules.reach.map(TranscriptStretch.init(reach:))
        super.init()
    }


    open var textOrigin: CGPoint { .zero }
    open var readingTop: CGFloat { 0 }
    open var holdsScroll: Bool { grown }
    public var atEnd: Bool { following && !(grown && reachesEnd == false) }
    open var hasMoreLayout: Bool { false }
    open var reachesEnd: Bool? { nil }
    open var revealsAtOnce: Bool { true }
    open func nextFrame() async {}
    open var isCurrentReader: Bool { false }
    open var isSeen: Bool { true }
    open var keepsHeld: Bool { false }
    open var holdsConversation: Bool { false }
    public enum Sought { case message(String), paragraph(String) }
    open var sought: Sought? { nil }

    public final func moving<Result>(_ change: () -> Result) -> Result {
        let enclosing = selfMoving
        selfMoving = true
        defer { selfMoving = enclosing }
        return change()
    }
    open func shiftScroll(by shift: CGFloat) {}
    open func letGoSelection() {}
    open func landAtEnd() {}
    open func willRestorePlace() {}
    open func open() {}
    open func didMove() {}
    open func layOutDocument(fromBlock block: Int) {}
    open func continueDocumentLayout() {}
    open func displayLink(target: Any, selector: Selector) -> CADisplayLink? { nil }
    open func attachment(blockID: String, ref: TranscriptAttachmentRef, role: String) -> NSTextAttachment {
        TranscriptAttachment(blockID: blockID)
    }
    open func attachmentIsVacant(_ blockID: String) -> Bool { false }
    open func growAttachments(_ progress: (CFTimeInterval) -> CGFloat) -> Bool { false }
    open func growthEased(since start: CFTimeInterval) -> CGFloat { 1 }
    open var turning: (blockID: String, byTop: Bool)? { nil }
    open func forgetAttachments(_ blockIDs: Set<String>) {}
    open func setAsideAttachments(_ blockIDs: Set<String>) {}
    open func placeHosted(_ frames: [String: CGRect], quotes: [String: QuoteHeader]) {}
    open func copyQuote(_ text: String) {}
    open func didReveal(row: String) {}
    open func pressIssue(_ issue: String?) {}
    open func didTake(_ step: TranscriptPressStep) {}
    open func didLay(_ step: TranscriptPressStep) {}
    open func stepFailed(issue: String, cause: String) {}
    open func foldWillToggle(_ group: String, open: Bool) {}
    open var revealBottom: CGFloat? { nil }
    open func sentStand(_ messageIDs: Set<String>) {}
    open func fitStyle(_ block: TranscriptBlock) throws -> NSParagraphStyle? { nil }


    public func starts() -> [Int] { startsCache }

    public func start(_ block: Int) -> Int { startsCache[block] }

    public func block(atCharacter character: Int) -> Int? {
        guard let block = section(atCharacter: character) else { return nil }
        guard !trails.isEmpty else { return block }
        let into = character - start(block)
        return into >= 0 && (into <= lengths[block] || trails[shown.blocks[block].id] == nil) ? block : nil
    }

    public func section(atCharacter character: Int) -> Int? {
        let starts = starts()
        guard !starts.isEmpty, character >= 0 else { return nil }
        var low = 0, high = starts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if starts[mid] <= character { low = mid } else { high = mid - 1 }
        }
        return low
    }

    public func location(at character: Int) -> (any NSTextLocation)? {
        content.location(content.documentRange.location, offsetBy: character)
    }

    public func lastFragmentFrame(ensuringLayout: Bool) -> CGRect? {
        var frame: CGRect?
        let options: NSTextLayoutFragment.EnumerationOptions = ensuringLayout ? [.reverse, .ensuresLayout] : [.reverse]
        _ = layout.enumerateTextLayoutFragments(from: content.documentRange.endLocation, options: options) { fragment in
            frame = fragment.layoutFragmentFrame
            return false
        }
        return frame
    }

    public func viewportBlocks() -> Set<String> {
        Set(shown.blocks[viewportPositions].lazy.map(\.id))
    }

    public var viewportPositions: Range<Int> {
        guard let viewport = layout.textViewportLayoutController.viewportRange,
              let first = section(atCharacter: content.offset(from: content.documentRange.location, to: viewport.location)),
              let last = section(atCharacter: content.offset(from: content.documentRange.location, to: viewport.endLocation)),
              shown.blocks.indices.contains(first), shown.blocks.indices.contains(last), first <= last else { return 0..<0 }
        return first..<(last + 1)
    }

    func updateOffsets(from first: Int) {
        startsCache.removeSubrange(first...)
        func after(_ block: Int) -> Int { lengths[block] + (trails.isEmpty ? 0 : trails[shown.blocks[block].id]?.length ?? 0) + 1 }
        var offset = first == 0 ? trails[""]?.length ?? 0 : startsCache[first - 1] + after(first - 1)
        for block in first..<lengths.count {
            startsCache.append(offset)
            offset += after(block)
        }
    }

    public func clearDocument() {
        clearQuotes()
        layoutPlace = nil
        seenPlace = nil
        answer = nil
        extent = TranscriptConversationExtent()
        stopLink()
        live = nil
        let gone = Set(knownBlocks.map(\.id)).union(sentBodies.keys)
        content.performEditingTransaction { storage.setAttributedString(NSAttributedString()) }
        if !gone.isEmpty { forgetAttachments(gone) }
        shown = .empty
        stretch = rules.reach.map(TranscriptStretch.init(reach:))
        native = [:]
        fitted = [:]
        sent = []
        sentBodies = [:]
        trails = [:]
        hiddenLive = []
        lengths = []
        startsCache = []
        index = [:]
        folds.openFolds = []
        folds.vacant = []
    }


    public func releaseLayoutPlace() { layoutPlace = nil }

    public func recordPlace(outside: Set<String> = []) -> Place? {
        guard let viewport = layout.textViewportLayoutController.viewportRange else { return nil }
        let top = readingTop
        let originY = textOrigin.y
        var place: Place?
        _ = layout.enumerateTextLayoutFragments(from: viewport.location, options: []) { fragment in
            let frame = fragment.layoutFragmentFrame
            guard frame.maxY + originY > top else { return true }
            let character = self.content.offset(from: self.content.documentRange.location, to: fragment.rangeInElement.location)
            if !self.trails.isEmpty, self.block(atCharacter: character) == nil { return true }
            if let block = self.block(atCharacter: character), self.shown.blocks.indices.contains(block) {
                if outside.contains(self.shown.blocks[block].id) { return fragment.rangeInElement.endLocation.compare(viewport.endLocation) == .orderedAscending }
                let line = fragment.textLineFragments.first { frame.minY + $0.typographicBounds.maxY + originY > top }
                place = Place(block: block, id: self.shown.blocks[block].id,
                              character: character - self.start(block) + (line?.characterRange.location ?? 0),
                              offset: frame.minY + (line?.typographicBounds.minY ?? 0) + originY - top)
            }
            return false
        }
        if outside.isEmpty, let place { seenPlace = place }
        return place
    }

    func standingPlace(outside: Set<String> = []) -> Place? {
        if !outside.isEmpty, layoutPlace.map({ outside.contains($0.id) }) ?? true, let place = recordPlace(outside: outside) { return place }
        if let place = layoutPlace ?? recordPlace() { return place }
        guard stretch != nil, var seen = seenPlace, let position = index[seen.id] else { return nil }
        seen.block = position
        return seen
    }

    @discardableResult
    public func restore(_ place: Place, at block: Int) -> Bool {
        moving {
            guard lengths.indices.contains(block) else { return false }
            let character = start(block) + (shown.blocks[block].id == place.id ? min(place.character, lengths[block]) : 0)
            guard let location = location(at: character),
                  let laying = layout.textLayoutFragment(for: location)?.rangeInElement else { return false }
            layout.ensureLayout(for: laying)
            guard let fragment = layout.textLayoutFragment(for: location) else { return false }
            let inElement = character - content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
            let line = fragment.textLineFragments.last { $0.characterRange.location <= inElement }
            let now = fragment.layoutFragmentFrame.minY + (line?.typographicBounds.minY ?? 0) + textOrigin.y - readingTop
            let shift = now - place.offset
            if abs(shift) > 0.01 { shiftScroll(by: shift) }
            return true
        }
    }

    public func keepingPlace(editStart: Int, removed: Int, inserted: Int, follows: Bool = true, outside: Set<String> = [],
                             _ change: () -> Void) {
        let wasAtEnd = follows && !pendingOpen && following && !holdsScroll
        moving {
            let place = wasAtEnd || pendingOpen ? nil : standingPlace(outside: outside)
            change()
            guard !pendingOpen else { return }
            if wasAtEnd {
                layoutPlace = nil
                landAtEnd()
            } else if var place {
                willRestorePlace()
                if let position = index[place.id] {
                    let movedDown = position > place.block
                    place.block = position
                    layoutPlace = hasMoreLayout && (movedDown || layoutPlace != nil) ? place : nil
                } else {
                    layoutPlace = nil
                    if place.block >= editStart + removed {
                        place.block += inserted - removed
                    } else if place.block >= editStart {
                        place.block = min(editStart, lengths.count - 1)
                    }
                }
                if place.block >= 0 { restore(place, at: place.block) }
                if !follows, let reached = reachesEnd { following = reached }
                if followAgain() { landAtEnd() }
            }
        }
        if pendingOpen {
            open()
            return
        }
        didMove()
    }


    deinit { reading?.cancel() }

    public func follow(_ next: @escaping @Sendable (Int) async -> TranscriptPressStep?) {
        ask = next
        readOn()
    }

    public func stopFollowing() {
        reading?.cancel()
        (reading, ask) = (nil, nil)
        (version, openingHeld) = (0, true)
    }

    public func openingStands() {
        guard openingHeld else { return }
        openingHeld = false
        readOn()
    }

    private func readOn() {
        guard reading == nil, let ask else { return }
        reading = Task { [weak self] in
            while let shown = self?.version, let step = await ask(shown) {
                guard !Task.isCancelled, let self, self.isCurrentReader else { return }
                self.receive(step)
                if self.openingHeld, !self.shown.blocks.isEmpty { break }
                await self.nextFrame()
                guard !Task.isCancelled else { return }
            }
            if !Task.isCancelled { self?.reading = nil }
        }
    }

    public func receive(_ step: TranscriptPressStep) {
        FaceLinkLog.during = .transcript(version: step.version)
        do {
            meetAnswer(in: step.edits)
            try lay(step)
        } catch {
            stepFailed(issue: "Transcript could not be applied: " + error.localizedDescription, cause: error.localizedDescription)
        }
    }

    func lay(_ step: TranscriptPressStep) throws {
        var undo: [TranscriptParagraphEdit] = []
        let apart = stretch?.apart ?? [:]
        do {
            try TranscriptParagraphEdit.check(step.edits, over: stretch?.paragraphs.count ?? shown.blocks.count)
            var edits = step.edits
            var held: Range<Int>?
            undo = stretch?.replace(step.edits) ?? []
            stretch?.join(step.joints)
            if let stretch {
                extent.replace(step.edits, joints: stretch.joints)
                let target = stretchTarget(through: step.edits, in: stretch)
                edits = stretch.edits(through: step.edits, to: target)
                held = target
            }
            let natives = try nativeParagraphs(edits)
            var affected = Set<String>()
            if let live { affected.formUnion(live.cuts.keys) }
            let continuing = takeContinuations(from: &edits, natives: natives, row: step.live?.rowID)
            if let line = step.live {
                if live?.messageID != line.rowID {
                    var next = Live(messageID: line.rowID, target: line.text, glyphs: line.glyphs, cuts: cuts(line),
                                    revealed: line.rowID == revealedRow ? line.glyphs.utf8.count : 0, streaming: line.streaming)
                    if line.streaming, !line.glyphs.isEmpty, rules.arrival == nil || (version > 0 && !knowsMessage(line.rowID)) {
                        layFromFirstWord(&next)
                    }
                    live = next
                } else if var live {
                    retarget(&live, line)
                    live.cuts = cuts(line)
                    live.streaming = line.streaming
                    self.live = live
                }
            } else { live = nil; stopLink() }
            if let line = step.live, !line.streaming || !pacesWords { catchUp() }
            pressIssue(step.issue)
            if !edits.isEmpty { grown = !pendingOpen && answer != nil && edits.contains { $0.inserted.contains { Self.isView($0.block) } } }
            isApplyingStep = true
            defer { isApplyingStep = false }
            try apply(edits, natives: natives, held: held, affected: affected, continuing: continuing)
            forgetGone(undo)
            version = step.version
            didTake(step)
            paceLive()
            if pendingOpen { open() }
            placeHostedViews()
            didLay(step)
        } catch {
            if stretch != nil {
                stretch?.replace(undo)
                stretch?.join(apart)
                extent.replace(undo, joints: stretch?.joints ?? [])
                forgetGone(step.edits)
            }
            throw error
        }
    }

    private func forgetGone(_ edits: [TranscriptParagraphEdit]) {
        let gone = Set(edits.lazy.flatMap(\.inserted).map(\.block.id)).filter { !knows($0) && sentBodies[$0] == nil }
        if !gone.isEmpty { forgetAttachments(gone) }
    }

    private func nativeParagraphs(_ edits: [TranscriptParagraphEdit]) throws -> [String: NativeParagraph] {
        var natives: [String: NativeParagraph] = [:]
        for paragraph in edits.lazy.flatMap(\.inserted) { natives[paragraph.block.id] = try nativeParagraph(paragraph) }
        return natives
    }

    private func apply(_ edits: [TranscriptParagraphEdit], natives: [String: NativeParagraph], held: Range<Int>?,
                       affected: Set<String> = [], continuing: [String: Continuation] = [:]) throws {
        func takeTargets() {
            if let held { stretch?.held = held }
            for (id, paragraph) in natives { native[id] = paragraph }
            for (id, next) in continuing {
                if let position = index[id] { shown.blocks[position] = next.block }
            }
        }
        guard let first = edits.first else {
            takeTargets()
            standSent()
            reveal(revealChanges(including: affected, continuing: continuing))
            return
        }
        let single = edits.count == 1
        let left = Set(edits.flatMap { edit in
            shown.blocks.dropFirst(edit.start).prefix(edit.removed).map(\.id)
        }).subtracting(natives.keys)
        liftHead(through: edits)
        let resolved: [ResolvedEdit]
        do { resolved = try edits.map { try resolve($0, paragraphs: natives) } } catch { standSent(); throw error }
        takeTargets()
        var firstChanged = first.start
        keepingPlace(editStart: first.start, removed: single ? first.removed : 0,
                     inserted: single ? first.inserted.count : 0) {
            content.performEditingTransaction {
                for edit in resolved.reversed() {
                    for block in shown.blocks[edit.paragraphs] { trails[block.id] = nil }
                    storage.replaceCharacters(in: edit.characters, with: edit.replacement)
                    lengths.replaceSubrange(edit.paragraphs, with: edit.bodies.map { $0.1.length })
                    shown.blocks.replaceSubrange(edit.paragraphs, with: edit.bodies.map { $0.0 })
                    for (block, body) in edit.bodies { rememberVisibility(block.id, body) }
                }
                for key in left { index[key] = nil }
                for position in first.start..<shown.blocks.count {
                    index[shown.blocks[position].id] = position
                }
                updateOffsets(from: first.start)
                let changes = revealChanges(including: affected, continuing: continuing)
                if let change = changes.first {
                    firstChanged = min(firstChanged, change.position)
                    splice(changes)
                }
                _ = placeSent()
            }
            layOutDocument(fromBlock: firstChanged)
        }
        continueDocumentLayout()
        let out = left.filter { index[$0] == nil }
        for key in out { native[key] = nil; fitted[key] = nil; hiddenLive.remove(key) }
        let gone = out.filter { !knows($0) && sentBodies[$0] == nil }
        forgetAttachments(gone)
        setAsideAttachments(out.subtracting(gone))
        tellStanding()
    }

    @discardableResult
    func hold(_ target: Range<Int>) -> Bool {
        guard let stretch else { return false }
        guard stretch.held != target else { return true }
        measureHeld(leaving: target)
        let edits = stretch.edits(through: [], to: target)
        do { try apply(edits, natives: nativeParagraphs(edits), held: target) } catch {
            pressIssue("The transcript could not be drawn: " + error.localizedDescription)
            return false
        }
        placeHostedViews()
        return true
    }

    func words(from position: Int) {
        if grown, !shown.blocks[position...].contains(where: Self.isView) { grown = false }
    }

    private static func isView(_ block: TranscriptBlock) -> Bool {
        if case .attachment(.view) = block.kind { true } else { false }
    }

    private struct ResolvedEdit {
        var paragraphs: Range<Int>
        var characters: NSRange
        var replacement: NSAttributedString
        var bodies: [(TranscriptBlock, NSAttributedString)]
    }

    private func resolve(_ edit: TranscriptParagraphEdit, paragraphs: [String: NativeParagraph]) throws -> ResolvedEdit {
        let count = shown.blocks.count, at = edit.start, removed = edit.removed
        let replacement = NSMutableAttributedString()
        let from: Int, to: Int
        let inserted = try edit.inserted.map { paragraph -> (TranscriptBlock, NSAttributedString, NSAttributedString) in
            guard let value = paragraphs[paragraph.block.id] else {
                throw CocoaError(.coderReadCorrupt, userInfo: [NSLocalizedDescriptionKey: "A prepared transcript paragraph is missing."])
            }
            return (paragraph.block, visible(paragraph.block.id, value), value.separator)
        }
        if at + removed < count {
            from = start(at)
            to = start(at + removed)
            for (_, body, separator) in inserted { replacement.append(body); replacement.append(separator) }
        } else if inserted.isEmpty {
            from = at > 0 ? start(at) - 1 : 0
            to = storage.length
        } else {
            from = removed > 0 ? start(at) : storage.length
            to = storage.length
            if removed == 0, let last = shown.blocks.last {
                guard let separator = (paragraphs[last.id] ?? native[last.id])?.separator else {
                    throw CocoaError(.coderReadCorrupt, userInfo: [NSLocalizedDescriptionKey: "The transcript separator is missing."])
                }
                replacement.append(separator)
            }
            for (offset, value) in inserted.enumerated() {
                if offset > 0 { replacement.append(inserted[offset - 1].2) }
                replacement.append(value.1)
            }
        }
        return ResolvedEdit(paragraphs: at..<(at + removed), characters: NSRange(location: from, length: to - from),
                            replacement: replacement, bodies: inserted.map { ($0.0, $0.1) })
    }

    private func rememberVisibility(_ key: String, _ body: NSAttributedString) {
        if body.length > 0, body.attribute(TranscriptKey.liveHidden, at: 0, effectiveRange: nil) as? Bool == true {
            hiddenLive.insert(key)
        } else { hiddenLive.remove(key) }
    }

    func visibleLength(_ blockID: String, _ paragraph: NativeParagraph) -> Int? {
        guard let live, let cuts = live.cuts[blockID] else { return paragraph.length }
        if live.revealed >= live.glyphs.utf8.count { return paragraph.length }
        var low = 0
        var high = cuts.count
        while low < high {
            let mid = low + (high - low) / 2
            if cuts[mid].utf8End <= live.revealed { low = mid + 1 } else { high = mid }
        }
        guard low > 0 else { return nil }
        return min(paragraph.length, cuts[low - 1].utf16End)
    }

    private func visible(_ blockID: String, _ paragraph: NativeParagraph) -> NSAttributedString {
        guard let length = visibleLength(blockID, paragraph) else { return paragraph.hidden }
        return paragraph.slice(NSRange(location: 0, length: length))
    }

    func nativeParagraph(_ paragraph: TranscriptRenderedParagraph) throws -> NativeParagraph {
        if let continued = native[paragraph.block.id]?.continuing(paragraph) { return continued }
        let body = NSMutableAttributedString(attributedString: try NSAttributedString(paragraph.body, including: TranscriptAttributes.self))
#if canImport(AppKit)
        TranscriptLook.Mac.ink(body)
#endif
        if case .attachment(let ref) = paragraph.block.kind, body.length > 0 {
            body.addAttribute(.attachment, value: attachment(blockID: paragraph.block.id, ref: ref, role: paragraph.block.role),
                              range: NSRange(location: 0, length: body.length))
            if attachmentIsVacant(paragraph.block.id) { folds.vacant.insert(paragraph.block.id) } else { folds.vacant.remove(paragraph.block.id) }
        }
        let made = try NativeParagraph(body: body,
            separator: NSAttributedString(paragraph.separator, including: TranscriptAttributes.self), prepared: paragraph)
        let fit = try fitStyle(paragraph.block).map(made.styled) ?? made
        fitted[paragraph.block.id] = fitWidth
        return fit
    }

    public func forgetFits() {
        fitWidth += 1
        extent.forgetMeasures()
    }

    public func viewportBand(wide: Bool) -> Range<Int>? {
        guard isSeen else { return nil }
        let seen = viewportPositions
        guard !seen.isEmpty else { return nil }
        guard wide else { return seen }
        return max(0, seen.lowerBound - seen.count)..<min(shown.blocks.count, seen.upperBound + seen.count)
    }

    public func advanceDocumentLayout() {
        let deadline = CACurrentMediaTime() + 0.006
        while let offset = layoutOffset, CACurrentMediaTime() < deadline {
            let first = section(atCharacter: offset)
            let end = first.map { min(lengths.count, $0 + 32) }
            if let first, let end { refit(first..<end) }
            guard let from = location(at: offset) else { layoutOffset = nil; return }
            let stop = end.map { $0 < lengths.count ? start($0) : storage.length } ?? storage.length
            var reached = offset
            _ = layout.enumerateTextLayoutFragments(from: from, options: [.ensuresLayout]) { fragment in
                reached = self.content.offset(from: self.content.documentRange.location, to: fragment.rangeInElement.endLocation)
                return reached < stop && CACurrentMediaTime() < deadline
            }
            layoutOffset = reached > offset && reached < storage.length ? reached : nil
        }
    }

    public func refitViewport() {
        if let band = viewportBand(wide: true) { refit(band) }
    }

    public func refit(_ positions: Range<Int>) {
        let owed = positions.clamped(to: shown.blocks.indices).filter { position in
            fitted[shown.blocks[position].id] != fitWidth && !hiddenLive.contains(shown.blocks[position].id)
        }
        guard !owed.isEmpty else { return }
        let fits: [(Int, NSParagraphStyle)]
        do {
            fits = try owed.compactMap { position -> (Int, NSParagraphStyle)? in
                guard let style = try fitStyle(shown.blocks[position]) else { return nil }
                return (position, style)
            }
        } catch {
            pressIssue("The transcript could not be fitted to this width: " + error.localizedDescription)
            return
        }
        for position in owed { fitted[shown.blocks[position].id] = fitWidth }
        guard !fits.isEmpty else { return }
        content.performEditingTransaction {
            for (position, style) in fits {
                let id = shown.blocks[position].id
                if let paragraph = native[id] { native[id] = paragraph.styled(style) }
                let from = start(position)
                let range = NSRange(location: from, length: min(lengths[position] + 1, storage.length - from))
                TranscriptRenderer.refit(storage, range: range, to: style)
            }
        }
    }

    public func placeHostedViews() {
        guard let viewport = layout.textViewportLayoutController.viewportRange else { return clearQuotes() }
        let origin = textOrigin
        var frames: [String: CGRect] = [:], quotes: [String: QuoteHeader] = [:]
        _ = layout.enumerateTextLayoutFragments(from: viewport.location, options: []) { fragment in
            guard fragment.rangeInElement.location.compare(viewport.endLocation) == .orderedAscending else { return false }
            if let quote = fragment as? TranscriptQuoteFragment, let header = quote.header {
                quotes[header.id] = QuoteHeader(frame: header.frame.offsetBy(dx: origin.x, dy: origin.y), fromRight: quote.readsFromRight)
                return true
            }
            guard let paragraph = fragment.textElement as? NSTextParagraph, paragraph.attributedString.length > 0,
                  let attachment = paragraph.attributedString.attribute(.attachment, at: 0, effectiveRange: nil) as? TranscriptAttachment
            else { return true }
            let local = fragment.frameForTextAttachment(at: fragment.rangeInElement.location)
            guard local.width > 0, local.height > 0 else { return true }
            let frame = fragment.layoutFragmentFrame
            frames[attachment.blockID] = local.offsetBy(dx: frame.minX + origin.x, dy: frame.minY + origin.y)
            return true
        }
        placeHosted(frames, quotes: quotes)
    }


    private func retarget(_ live: inout Live, _ line: TranscriptLiveLine) {
        let previous = live.glyphs.utf8
        live.target = line.text
        live.glyphs = line.glyphs
        let glyphs = line.glyphs.utf8
        if !glyphs.starts(with: previous) || glyphs.index(glyphs.startIndex, offsetBy: previous.count).samePosition(in: line.glyphs) == nil {
            live.pacer = ChatStreamPacer(shown: glyphs.count)
            live.revealed = glyphs.count
        } else if previous.isEmpty && !glyphs.isEmpty {
            layFromFirstWord(&live)
        }
    }

    private func layFromFirstWord(_ live: inout Live) {
        live.pacer = rules.arrival == nil ? ChatStreamPacer() : ChatStreamPacer(shown: 0)
        live.revealed = advance(live)
    }

    private func advance(_ live: Live) -> Int {
        let now = CACurrentMediaTime()
        return rules.arrival.map { live.pacer.advance(live.glyphs, now: now, maxLagBytes: rules.maxLagBytes, arrival: $0) }
            ?? live.pacer.advance(live.glyphs, now: now, maxLagBytes: rules.maxLagBytes)
    }

    private func cuts(_ line: TranscriptLiveLine) -> [String: [TranscriptRevealCut]] {
        rules.arrival == nil ? line.cuts : line.cuts.merging(line.things.mapValues { [$0] }) { words, _ in words }
    }

    private func catchUp() {
        guard var live else { return }
        live.revealed = live.glyphs.utf8.count
        live.pacer = ChatStreamPacer(shown: live.revealed)
        self.live = live
    }

    private func paceLive() {
        guard let live else { return }
        guard live.revealed < live.glyphs.utf8.count else {
            stopLink()
            if !live.streaming {
                self.live = nil
                revealedRow = live.messageID
                didReveal(row: live.messageID)
            }
            return
        }
        guard link == nil, let link = displayLink(target: self, selector: #selector(tick(_:))) else { return }
        if let frames = rules.arrival?.frames {
            link.preferredFrameRateRange = CAFrameRateRange(minimum: frames / 2, maximum: frames, preferred: frames)
        }
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard var live, pacesWords else { return finishReveal() }
        let end = advance(live)
        guard end != live.revealed else { return }
        live.revealed = end
        self.live = live
        reveal(revealChanges())
        paceLive()
    }

    public func finishReveal() {
        guard link != nil else { return }
        stopLink()
        catchUp()
        reveal(revealChanges())
    }

    public func stopLink() {
        link?.invalidate()
        link = nil
    }

    func splice(_ changes: [RevealChange]) {
        guard let first = changes.first else { return }
        for change in changes.reversed() {
            let position = change.position, key = shown.blocks[position].id
            storage.replaceCharacters(in: change.range, with: change.replacement)
            lengths[position] = change.length
            if change.hidden { hiddenLive.insert(key) } else { hiddenLive.remove(key) }
        }
        if first.position + 1 < lengths.count { updateOffsets(from: first.position + 1) }
    }

    public func setFold(_ group: String, open: Bool) {
        let members = shown.blocks.indices.filter { position in
            let block = shown.blocks[position]
            if case .foldHeadline = block.kind, block.messageID == group { return true }
            return block.foldGroup == group
        }
        guard let first = members.first, let last = members.last else { return }
        let range = NSRange(location: start(first), length: start(last) + lengths[last] - start(first))
        foldWillToggle(group, open: open)
        keepingPlace(editStart: first, removed: 0, inserted: 0, follows: rules.foldFollowsEnd) {
            if open { folds.openFolds.insert(group) } else { folds.openFolds.remove(group) }
            extent.change(from: stretch?.headline(of: group) ?? 0)
            content.performEditingTransaction {
                storage.beginEditing()
                storage.edited(.editedAttributes, range: range, changeInLength: 0)
                storage.endEditing()
            }
            layOutDocument(fromBlock: first)
        }
        continueDocumentLayout()
    }

    public func relayoutAttachments(_ blockIDs: Set<String>, relaid: Bool) {
        var ranges: [NSTextRange] = []
        var turned: [NSRange] = []
        var first = shown.blocks.count
        for blockID in blockIDs {
            let own = index[blockID].map { (block: $0, characters: NSRange(location: start($0), length: lengths[$0])) }
            guard let found = own ?? sentPlace(of: blockID) else { continue }
            let vacant = attachmentIsVacant(blockID)
            if folds.vacant.contains(blockID) != vacant {
                if vacant { folds.vacant.insert(blockID) } else { folds.vacant.remove(blockID) }
                let following = min(NSMaxRange(found.characters) + 2, storage.length)
                turned.append(storage.mutableString.paragraphRange(
                    for: NSRange(location: found.characters.location, length: following - found.characters.location)))
            }
            guard let from = location(at: found.characters.location), let to = location(at: NSMaxRange(found.characters)),
                  let range = NSTextRange(location: from, end: to) else { continue }
            ranges.append(range)
            first = min(first, found.block)
        }
        guard !ranges.isEmpty else { return }
        let turn = relaid ? nil : turning.flatMap { blockIDs.contains($0.blockID) ? $0 : nil }
        if !relaid, turn != nil || answer != nil && blockIDs.contains(where: { index[$0].map { Self.isView(shown.blocks[$0]) } == true }) { grown = true }
        keepingPlace(editStart: first, removed: 0, inserted: 0, outside: turn.map { $0.byTop ? blockIDs.subtracting([$0.blockID]) : blockIDs } ?? blockIDs) {
            if !turned.isEmpty {
                content.performEditingTransaction {
                    storage.beginEditing()
                    for range in turned { storage.edited(.editedAttributes, range: range, changeInLength: 0) }
                    storage.endEditing()
                }
            }
            for range in ranges { layout.invalidateLayout(for: range) }
            layOutDocument(fromBlock: first)
            layout.textViewportLayoutController.layoutViewport()
        }
        if let turn { keepInSight(turn.blockID) }
        continueDocumentLayout()
        placeHostedViews()
    }

    private func keepInSight(_ blockID: String) {
        guard !pendingOpen, let position = index[blockID], let frame = blockFrame(position) else { return }
        guard frame.maxY + textOrigin.y <= readingTop + NativeAgentSpacing.md else { return }
        layoutPlace = nil
        moving { shiftScroll(by: frame.minY + textOrigin.y - readingTop) }
        didMove()
    }
}
