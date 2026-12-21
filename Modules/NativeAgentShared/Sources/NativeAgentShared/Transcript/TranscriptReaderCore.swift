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
// Blueprint: | `TranscriptReaderCore.swift` | TextKit document edits, the reader's place held by line while the document lays out in timed slices, paced reveal, folds and hosted views; paragraphs fitted to the reader's own width and, on the Mac, given the window's own inks; the user's sent messages drawn after the document's end until it carries them |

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

    public struct RevealChange {
        public let position: Int
        public let body: NSAttributedString
        public let hidden: Bool
        public let oldLength: Int
        public let wasHidden: Bool
    }

    public struct Place: Equatable {
        public internal(set) var block: Int
        public let id: String
        let character: Int
        let offset: CGFloat
    }

    private struct NativeParagraph {
        var body: NSAttributedString
        var separator: NSAttributedString
        var hidden: NSAttributedString

        func styled(_ style: NSParagraphStyle) -> NativeParagraph {
            func restyled(_ text: NSAttributedString) -> NSAttributedString {
                let out = NSMutableAttributedString(attributedString: text)
                out.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: out.length))
                return out
            }
            return NativeParagraph(body: restyled(body), separator: restyled(separator), hidden: restyled(hidden))
        }
    }

    public let layout: NSTextLayoutManager
    public let content: NSTextContentStorage
    public let storage: NSTextStorage
    public let folds: TranscriptLayoutDelegate
    public let rules: TranscriptReaderRules

    private var feedObservation: Task<Void, Never>?
    private var layoutPlace: Place?
    public var layoutOffset: Int?
    public var readerID = UUID()
    public var appliedScript: UUID?
    public var pendingOpen = true
    public private(set) var selfMoving = false
    public var following = true
    public private(set) var shown = TranscriptDocument.empty
    public private(set) var lengths: [Int] = []
    private var startsCache: [Int] = []
    public private(set) var index: [String: Int] = [:]
    private var native: [String: NativeParagraph] = [:]
    private var fitted: [String: Int] = [:]
    private var fitWidth = 0
    public private(set) var hiddenLive: Set<String> = []
    public private(set) var live: Live?
    private var revealedRow: String?
    private var link: CADisplayLink?
    private var sent: [[TranscriptRenderedParagraph]] = []
    private var sentBodies: [String: NativeParagraph] = [:]
    private var sentLength = 0
    private var documentLength: Int { storage.length - sentLength }

    public init(content: NSTextContentStorage, layout: NSTextLayoutManager, storage: NSTextStorage, folds: TranscriptLayoutDelegate,
                rules: TranscriptReaderRules) {
        self.content = content
        self.layout = layout
        self.storage = storage
        self.folds = folds
        self.rules = rules
        super.init()
    }


    open var textOrigin: CGPoint { .zero }
    open var readingTop: CGFloat { 0 }
    open var holdsScroll: Bool { false }
    open var hasMoreLayout: Bool { false }
    open var reachesEnd: Bool? { nil }
    open var revealsAtOnce: Bool { true }
    open var feed: FaceFeed? { nil }
    open var feedSession: String? { nil }
    open var isCurrentReader: Bool { false }

    public final func moving<Result>(_ change: () -> Result) -> Result {
        let enclosing = selfMoving
        selfMoving = true
        defer { selfMoving = enclosing }
        return change()
    }
    open func shiftScroll(by shift: CGFloat) {}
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
    open func forgetAttachments(_ blockIDs: Set<String>) {}
    open func placeHosted(_ frames: [String: CGRect]) {}
    open func acknowledge(_ receipt: TranscriptReaderReceipt) {}
    open func pressIssue(_ issue: String?) {}
    open func didAcceptScript(_ packet: TranscriptPressEdits) {}
    open func didApplyScript(_ packet: TranscriptPressEdits) {}
    open func scriptFailed(issue: String, cause: String) {}
    open func foldWillToggle(rows: [String], open: Bool) {}
    open func applyReveal(including previousReveal: [String] = []) {}
    open func sentCarried(_ messageIDs: Set<String>) {}
    open func fitStyle(_ block: TranscriptBlock) throws -> NSParagraphStyle? { nil }


    public func starts() -> [Int] { startsCache }

    public func start(_ block: Int) -> Int { startsCache[block] }

    public func block(atCharacter character: Int) -> Int? {
        let starts = starts()
        guard !starts.isEmpty, character >= 0, sentLength == 0 || character <= documentLength else { return nil }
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
        guard let range = layout.textViewportLayoutController.viewportRange else { return [] }
        let from = content.offset(from: content.documentRange.location, to: range.location)
        let to = content.offset(from: content.documentRange.location, to: range.endLocation)
        guard let first = block(atCharacter: from), let last = block(atCharacter: min(to, documentLength)),
              shown.blocks.indices.contains(first), shown.blocks.indices.contains(last), first <= last else { return [] }
        return Set(shown.blocks[first...last].map(\.id))
    }

    private func updateOffsets(from first: Int) {
        startsCache.removeSubrange(first...)
        var offset = first == 0 ? 0 : startsCache[first - 1] + lengths[first - 1] + 1
        for length in lengths[first...] {
            startsCache.append(offset)
            offset += length + 1
        }
    }

    public func clearDocument() {
        layoutPlace = nil
        stopLink()
        live = nil
        let gone = Set(shown.blocks.map(\.id)).union(sentBodies.keys)
        content.performEditingTransaction { storage.setAttributedString(NSAttributedString()) }
        if !gone.isEmpty { forgetAttachments(gone) }
        shown = .empty
        native = [:]
        fitted = [:]
        sent = []
        sentBodies = [:]
        sentLength = 0
        hiddenLive = []
        lengths = []
        startsCache = []
        index = [:]
        folds.openFolds = []
    }


    public func releaseLayoutPlace() { layoutPlace = nil }

    public func recordPlace() -> Place? {
        guard let viewport = layout.textViewportLayoutController.viewportRange else { return nil }
        let top = readingTop
        let originY = textOrigin.y
        var place: Place?
        _ = layout.enumerateTextLayoutFragments(from: viewport.location, options: []) { fragment in
            let frame = fragment.layoutFragmentFrame
            guard frame.maxY + originY > top else { return true }
            let character = self.content.offset(from: self.content.documentRange.location, to: fragment.rangeInElement.location)
            if let block = self.block(atCharacter: character), self.shown.blocks.indices.contains(block) {
                let line = fragment.textLineFragments.first { frame.minY + $0.typographicBounds.maxY + originY > top }
                place = Place(block: block, id: self.shown.blocks[block].id,
                              character: character - self.start(block) + (line?.characterRange.location ?? 0),
                              offset: frame.minY + (line?.typographicBounds.minY ?? 0) + originY - top)
            }
            return false
        }
        return place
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

    public func keepingPlace(editStart: Int, removed: Int, inserted: Int, follows: Bool = true,
                             _ change: () -> Void) {
        let wasAtEnd = follows && !pendingOpen && following && !holdsScroll
        moving {
            let place = wasAtEnd || pendingOpen ? nil : layoutPlace ?? recordPlace()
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
            }
        }
        if pendingOpen {
            open()
            return
        }
        didMove()
    }


    deinit { feedObservation?.cancel() }

    public func releaseFeedSelection() {
        feedObservation?.cancel()
        feedObservation = nil
    }

    public func observeFeed() {
        releaseFeedSelection()
        guard let feed, let session = feedSession else { return }
        let id = readerID
        let selection = feed.slot(.transcript(session: session)).selection("press:" + id.uuidString, as: TranscriptFace.self) { $0?.readers[id] }
        let initial = selection.part
        let initialID = initial?.id
        let packets = Observations { selection.part }
        feedObservation = Task { [weak self] in
            for await packet in packets.drop(while: { $0?.id == initialID }) {
                guard !Task.isCancelled, let self, self.readerID == id, self.isCurrentReader else { return }
                if let packet { self.receive(packet) }
            }
        }
        if let initial { receive(initial) }
    }

    public func receive(_ packet: TranscriptPressEdits) {
        guard packet.id != appliedScript else { return }
        guard packet.base == appliedScript else {
            acknowledge(.rebase)
            return
        }
        FaceLinkLog.during = .transcript(script: packet.id)
        do {
            var end = 0
            for edit in packet.edits {
                guard edit.start >= end, edit.start <= shown.blocks.count, edit.removed >= 0,
                      edit.removed <= shown.blocks.count - edit.start else {
                    throw CocoaError(.coderReadCorrupt, userInfo: [NSLocalizedDescriptionKey: "The transcript script has an invalid paragraph range."])
                }
                end = edit.start + edit.removed
            }
            var replacements: [String: NativeParagraph] = [:]
            for paragraph in packet.edits.lazy.flatMap(\.inserted) {
                replacements[paragraph.block.id] = try nativeParagraph(paragraph)
            }
            let previousReveal = live?.cuts.keys.map { $0 } ?? []
            if let line = packet.live {
                if live?.messageID != line.rowID {
                    live = Live(messageID: line.rowID, target: line.text, glyphs: line.glyphs, cuts: line.cuts,
                                revealed: line.rowID == revealedRow ? line.glyphs.utf8.count : 0, streaming: line.streaming)
                } else if var live {
                    retarget(&live, line)
                    live.cuts = line.cuts
                    live.streaming = line.streaming
                    self.live = live
                }
            } else { live = nil; stopLink() }
            if revealsAtOnce, var live { live.revealed = live.glyphs.utf8.count; self.live = live }
            pressIssue(packet.issue)
            let changed = packet.edits
            if let first = changed.first {
                let single = changed.count == 1
                let gone = Set(changed.flatMap { edit in
                    shown.blocks.dropFirst(edit.start).prefix(edit.removed).map(\.id)
                }).subtracting(replacements.keys)
                let resolved = try changed.map { try resolve($0, paragraphs: replacements) }
                for (id, paragraph) in replacements { native[id] = paragraph }
                var carriedSends: [[TranscriptRenderedParagraph]] = []
                keepingPlace(editStart: first.start, removed: single ? first.removed : 0,
                             inserted: single ? first.inserted.count : 0) {
                    content.performEditingTransaction {
                        dropSentTail()
                        for edit in resolved.reversed() {
                            storage.replaceCharacters(in: edit.characters, with: edit.replacement)
                            lengths.replaceSubrange(edit.paragraphs, with: edit.bodies.map { $0.1.length })
                            shown.blocks.replaceSubrange(edit.paragraphs, with: edit.bodies.map { $0.0 })
                            for (block, body) in edit.bodies { rememberVisibility(block.id, body) }
                        }
                        for key in gone { index[key] = nil }
                        for position in first.start..<shown.blocks.count {
                            index[shown.blocks[position].id] = position
                        }
                        updateOffsets(from: first.start)
                        carriedSends = appendSentTail()
                    }
                    layOutDocument(fromBlock: first.start)
                }
                continueDocumentLayout()
                for key in gone { native[key] = nil; fitted[key] = nil; hiddenLive.remove(key) }
                forgetAttachments(gone)
                settleCarried(carriedSends)
            }
            appliedScript = packet.id
            didAcceptScript(packet)
            acknowledge(.applied(script: packet.id))
            applyReveal(including: previousReveal)
            paceLive()
            if pendingOpen { open() }
            placeHostedViews()
            didApplyScript(packet)
        } catch {
            scriptFailed(issue: "Transcript could not be applied: " + error.localizedDescription, cause: error.localizedDescription)
            acknowledge(.rejected(script: packet.id, cause: error.localizedDescription))
        }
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
            to = documentLength
        } else {
            from = removed > 0 ? start(at) : documentLength
            to = documentLength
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

    private func visibleLength(_ blockID: String, _ paragraph: NativeParagraph) -> Int? {
        guard let live, let cuts = live.cuts[blockID] else { return paragraph.body.length }
        if live.revealed >= live.glyphs.utf8.count { return paragraph.body.length }
        var low = 0
        var high = cuts.count
        while low < high {
            let mid = low + (high - low) / 2
            if cuts[mid].utf8End <= live.revealed { low = mid + 1 } else { high = mid }
        }
        guard low > 0 else { return nil }
        return min(paragraph.body.length, cuts[low - 1].utf16End)
    }

    private func visible(_ blockID: String, _ paragraph: NativeParagraph) -> NSAttributedString {
        guard let length = visibleLength(blockID, paragraph) else { return paragraph.hidden }
        if length == paragraph.body.length { return paragraph.body }
        return paragraph.body.attributedSubstring(from: NSRange(location: 0, length: length))
    }

    private func nativeParagraph(_ paragraph: TranscriptRenderedParagraph) throws -> NativeParagraph {
        let body = NSMutableAttributedString(attributedString: try NSAttributedString(paragraph.body, including: TranscriptAttributes.self))
#if canImport(AppKit)
        TranscriptLook.Mac.ink(body)
#endif
        if case .attachment(let ref) = paragraph.block.kind, body.length > 0 {
            body.addAttribute(.attachment, value: attachment(blockID: paragraph.block.id, ref: ref, role: paragraph.block.role),
                              range: NSRange(location: 0, length: body.length))
        }
        let made = try NativeParagraph(body: body,
            separator: NSAttributedString(paragraph.separator, including: TranscriptAttributes.self),
            hidden: NSAttributedString(paragraph.hidden, including: TranscriptAttributes.self))
        let fit = try fitStyle(paragraph.block).map(made.styled) ?? made
        fitted[paragraph.block.id] = fitWidth
        return fit
    }

    public func forgetFits() { fitWidth += 1 }

    public func viewportBand(wide: Bool) -> Range<Int>? {
        guard let viewport = layout.textViewportLayoutController.viewportRange,
              let first = block(atCharacter: content.offset(from: content.documentRange.location, to: viewport.location)),
              let last = block(atCharacter: min(documentLength, content.offset(from: content.documentRange.location, to: viewport.endLocation)))
        else { return nil }
        let reach = wide ? max(1, last - first + 1) : 0
        return max(0, first - reach)..<min(shown.blocks.count, last + reach + 1)
    }

    public func advanceDocumentLayout() {
        let deadline = CACurrentMediaTime() + 0.006
        while let offset = layoutOffset, CACurrentMediaTime() < deadline {
            let first = block(atCharacter: offset)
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
                storage.addAttribute(.paragraphStyle, value: style,
                                     range: NSRange(location: from, length: min(lengths[position] + 1, documentLength - from)))
            }
        }
    }

    public func showSent(_ rows: [[TranscriptRenderedParagraph]]) {
        let arrived = rows.filter { carried($0) }
        let next = rows.filter { !carried($0) }
        defer { settleCarried(arrived) }
        guard next != sent else { return }
        var bodies: [String: NativeParagraph] = [:]
        do {
            for paragraph in next.joined() { bodies[paragraph.block.id] = try nativeParagraph(paragraph) }
        } catch {
            pressIssue("Your message could not be drawn: " + error.localizedDescription)
            return
        }
        let dropped = Set(sentBodies.keys).subtracting(bodies.keys).filter { index[$0] == nil }
        sent = next
        sentBodies = bodies
        keepingPlace(editStart: shown.blocks.count, removed: 0, inserted: 0) {
            content.performEditingTransaction {
                dropSentTail()
                _ = appendSentTail()
            }
            layOutDocument(fromBlock: shown.blocks.count)
        }
        continueDocumentLayout()
        forgetAttachments(dropped)
        placeHostedViews()
    }

    private func carried(_ row: [TranscriptRenderedParagraph]) -> Bool {
        row.contains { index[$0.block.id] != nil }
    }

    private func settleCarried(_ rows: [[TranscriptRenderedParagraph]]) {
        guard !rows.isEmpty else { return }
        forgetAttachments(Set(rows.joined().map(\.block.id).filter { index[$0] == nil }))
        sentCarried(Set(rows.compactMap { $0.first?.block.messageID }))
    }

    private func dropSentTail() {
        guard sentLength > 0 else { return }
        storage.deleteCharacters(in: NSRange(location: documentLength, length: sentLength))
        sentLength = 0
    }

    private func appendSentTail() -> [[TranscriptRenderedParagraph]] {
        guard !sent.isEmpty else { return [] }
        let gone = sent.filter { carried($0) }
        sent.removeAll { carried($0) }
        for paragraph in gone.joined() { sentBodies[paragraph.block.id] = nil }
        let tail = NSMutableAttributedString()
        var separator = shown.blocks.last.flatMap { native[$0.id]?.separator }
        for paragraph in sent.joined() {
            guard let body = sentBodies[paragraph.block.id] else { continue }
            if let separator { tail.append(separator) }
            tail.append(body.body)
            separator = body.separator
        }
        if tail.length > 0 { storage.append(tail) }
        sentLength = tail.length
        return gone
    }

    public func placeHostedViews() {
        guard let viewport = layout.textViewportLayoutController.viewportRange else { return }
        let origin = textOrigin
        var frames: [String: CGRect] = [:]
        _ = layout.enumerateTextLayoutFragments(from: viewport.location, options: []) { fragment in
            guard fragment.rangeInElement.location.compare(viewport.endLocation) == .orderedAscending else { return false }
            guard let paragraph = fragment.textElement as? NSTextParagraph, paragraph.attributedString.length > 0,
                  let attachment = paragraph.attributedString.attribute(.attachment, at: 0, effectiveRange: nil) as? TranscriptAttachment
            else { return true }
            let local = fragment.frameForTextAttachment(at: fragment.rangeInElement.location)
            guard local.width > 0, local.height > 0 else { return true }
            let frame = fragment.layoutFragmentFrame
            frames[attachment.blockID] = local.offsetBy(dx: frame.minX + origin.x, dy: frame.minY + origin.y)
            return true
        }
        placeHosted(frames)
    }


    private func retarget(_ live: inout Live, _ line: TranscriptLiveLine) {
        if !line.glyphs.hasPrefix(live.glyphs) {
            live.pacer = ChatStreamPacer()
            live.revealed = line.glyphs.utf8.count
        }
        live.target = line.text
        live.glyphs = line.glyphs
    }

    private func paceLive() {
        guard live != nil else { return }
        if revealsAtOnce {
            step(now: nil)
        } else if link == nil, let link = displayLink(target: self, selector: #selector(tick(_:))) {
            link.add(to: .main, forMode: .common)
            self.link = link
        }
    }

    @objc private func tick(_ link: CADisplayLink) {
        step(now: revealsAtOnce ? nil : CACurrentMediaTime())
    }

    private func step(now: CFTimeInterval?) {
        guard var live else {
            stopLink()
            return
        }
        let total = live.glyphs.utf8.count
        if let now {
            live.revealed = live.pacer.advance(live.glyphs, now: now, maxLagBytes: rules.maxLagBytes)
        } else {
            live.revealed = total
        }
        let caughtUp = live.revealed >= total
        self.live = live
        applyReveal()
        if caughtUp && !live.streaming {
            self.live = nil
            revealedRow = live.messageID
            acknowledge(.revealed(row: live.messageID))
        }
        if caughtUp { stopLink() }
    }

    public func stopLink() {
        link?.invalidate()
        link = nil
    }

    public func revealChanges(including previousReveal: [String]) -> [RevealChange] {
        var changes: [RevealChange] = []
        for key in Set(live?.cuts.keys.map { $0 } ?? []).union(previousReveal).union(hiddenLive) {
            guard let position = index[key], lengths.indices.contains(position), shown.blocks.indices.contains(position),
                  let paragraph = native[key] else { continue }
            let hidden = visibleLength(key, paragraph) == nil
            let body = visible(key, paragraph)
            let wasHidden = hiddenLive.contains(key)
            let oldLength = lengths[position]
            guard body.length != oldLength || wasHidden != hidden else { continue }
            changes.append(RevealChange(position: position, body: body, hidden: hidden, oldLength: oldLength, wasHidden: wasHidden))
        }
        changes.sort { $0.position < $1.position }
        return changes
    }

    public func splice(_ changes: [RevealChange], coalesced: Bool) {
        guard let firstPosition = changes.first?.position else { return }
        let edits = changes.map { change -> (change: RevealChange, characters: NSRange, replacement: NSAttributedString) in
            let prefix = !change.wasHidden && !change.hidden && change.body.length > change.oldLength ? change.oldLength : 0
            return (change, NSRange(location: start(change.position) + prefix, length: change.oldLength - prefix),
                    change.body.attributedSubstring(from: NSRange(location: prefix, length: change.body.length - prefix)))
        }
        content.performEditingTransaction {
            if coalesced {
                let replacement = NSMutableAttributedString()
                var cursor = edits[0].characters.location
                for edit in edits {
                    if cursor < edit.characters.location {
                        replacement.append(storage.attributedSubstring(from: NSRange(location: cursor, length: edit.characters.location - cursor)))
                    }
                    replacement.append(edit.replacement)
                    cursor = NSMaxRange(edit.characters)
                }
                let from = edits[0].characters.location
                storage.replaceCharacters(in: NSRange(location: from, length: NSMaxRange(edits[edits.count - 1].characters) - from),
                                          with: replacement)
            } else {
                for edit in edits.reversed() { storage.replaceCharacters(in: edit.characters, with: edit.replacement) }
            }
            for edit in edits {
                lengths[edit.change.position] = edit.change.body.length
                let key = shown.blocks[edit.change.position].id
                if edit.change.hidden { hiddenLive.insert(key) } else { hiddenLive.remove(key) }
            }
            if firstPosition + 1 < lengths.count { updateOffsets(from: firstPosition + 1) }
        }
    }


    public func setFold(_ group: String, open: Bool) {
        let members = shown.blocks.indices.filter { position in
            let block = shown.blocks[position]
            if case .foldHeadline = block.kind, block.messageID == group { return true }
            return block.foldGroup == group
        }
        guard let first = members.first, let last = members.last else { return }
        let range = NSRange(location: start(first), length: start(last) + lengths[last] - start(first))
        let rows = members.compactMap { position -> String? in
            guard case .foldDetail = shown.blocks[position].kind else { return nil }
            return shown.blocks[position].messageID
        }
        foldWillToggle(rows: rows, open: open)
        keepingPlace(editStart: first, removed: 0, inserted: 0, follows: rules.foldFollowsEnd) {
            if open { folds.openFolds.insert(group) } else { folds.openFolds.remove(group) }
            content.performEditingTransaction {
                storage.beginEditing()
                storage.edited(.editedAttributes, range: range, changeInLength: 0)
                storage.endEditing()
            }
            layOutDocument(fromBlock: first)
        }
        continueDocumentLayout()
    }

    public func relayoutAttachments(_ blockIDs: Set<String>) {
        var ranges: [Int: NSTextRange] = [:]
        for blockID in blockIDs {
            let position: Int, characters: NSRange
            if let found = index[blockID] {
                position = found
                characters = NSRange(location: start(found), length: lengths[found])
            } else if sentBodies[blockID] != nil {
                position = shown.blocks.count
                characters = NSRange(location: documentLength, length: sentLength)
            } else { continue }
            guard ranges[position] == nil, let from = location(at: characters.location),
                  let to = location(at: NSMaxRange(characters)) else { continue }
            ranges[position] = NSTextRange(location: from, end: to)
        }
        guard let first = ranges.keys.min() else { return }
        keepingPlace(editStart: first, removed: 0, inserted: 0) {
            for range in ranges.values { layout.invalidateLayout(for: range) }
            layOutDocument(fromBlock: first)
            layout.textViewportLayoutController.layoutViewport()
        }
        continueDocumentLayout()
        placeHostedViews()
    }
}
