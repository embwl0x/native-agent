import CoreGraphics
import Foundation
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif
// Blueprint: | `TranscriptReaderCore+Sight.swift` | The replies with a line or attachment in sight and those whose final block the reader reached, across the whole held document on either screen, with one reading action per visible reply in document order |

extension TranscriptReaderCore {
    public struct ReplySight: Equatable, Sendable {
        public var visible: Set<String> = []
        public var ended: Set<String> = []
        public init() {}
    }

    public func readingActions(above bottom: CGFloat, eligible: (String) -> Bool) -> [(id: String, name: String)] {
        guard !isApplyingStep else { return [] }
        var taken = Set<String>()
        let ids = inSight(above: bottom).compactMap { part -> String? in
            let block = shown.blocks[part.position]
            let id = block.messageID
            guard block.isAnswer, id != live?.messageID, taken.insert(id).inserted, eligible(id) else { return nil }
            return id
        }
        return ids.enumerated().map { index, id in
            (id, ids.count == 1 ? "Read reply aloud" : "Read reply \(index + 1) of \(ids.count) aloud")
        }
    }

    struct SeenPart {
        let position: Int
        var characters: Range<Int>
    }

    struct Viewport: Equatable {
        let range: NSRange?
        let origin: CGPoint
        let width: CGFloat?
        let version: Int
        let top: CGFloat
        var bottom: CGFloat = 0
        var ends = false
    }

    func viewport() -> Viewport {
        let range = layout.textViewportLayoutController.viewportRange.map {
            NSRange(location: content.offset(from: content.documentRange.location, to: $0.location),
                    length: content.offset(from: $0.location, to: $0.endLocation))
        }
        return Viewport(range: range, origin: textOrigin, width: layout.textContainer?.size.width, version: version,
                        top: sightTop)
    }

    public func invalidateSight() { seen = nil }

    private struct Hosts {
        var frames: [String: CGRect] = [:]
        var quotes: [String: QuoteHeader] = [:]

        @MainActor mutating func take(_ fragment: NSTextLayoutFragment, origin: CGPoint) {
            if let quote = fragment as? TranscriptQuoteFragment, let header = quote.header {
                quotes[header.id] = QuoteHeader(frame: header.frame.offsetBy(dx: origin.x, dy: origin.y), fromRight: quote.readsFromRight)
                return
            }
            guard let paragraph = fragment.textElement as? NSTextParagraph, paragraph.attributedString.length > 0,
                  let attachment = unsafe paragraph.attributedString.attribute(.attachment, at: 0, effectiveRange: nil) as? TranscriptAttachment
            else { return }
            let local = fragment.frameForTextAttachment(at: fragment.rangeInElement.location)
            guard local.width > 0, local.height > 0 else { return }
            let frame = fragment.layoutFragmentFrame
            frames[attachment.blockID] = local.offsetBy(dx: frame.minX + origin.x, dy: frame.minY + origin.y)
        }
    }

    func inSight(above bottom: CGFloat) -> [SeenPart] { walk(above: bottom, hosting: nil).parts }

    func walk(above bottom: CGFloat, hosting: Viewport?, receipts: ((String) -> Bool)? = nil) -> (parts: [SeenPart], ids: Set<String>) {
        guard let viewport = layout.textViewportLayoutController.viewportRange else {
            if hosting != nil { placed = nil; clearQuotes() }
            return ([], [])
        }
        let top = sightTop, origin = textOrigin
        var parts: [SeenPart] = [], taken = Set<String>(), hosts = Hosts()
        if let hosting { placed = hosting }
        _ = layout.enumerateTextLayoutFragments(from: viewport.location, options: []) { fragment in
            let place = fragment.rangeInElement.location
            guard place.compare(viewport.endLocation) == .orderedAscending else { return false }
            if hosting != nil { hosts.take(fragment, origin: origin) }
            let frame = fragment.layoutFragmentFrame.offsetBy(dx: 0, dy: origin.y)
            guard bottom > top, frame.minY < bottom else { return hosting != nil }
            guard frame.maxY > top else { return true }
            guard fragment.state == .layoutAvailable else { self.folds.needsSight = true; return true }
            let character = self.content.offset(from: self.content.documentRange.location, to: place)
            guard let position = self.block(atCharacter: character), self.shown.blocks.indices.contains(position) else { return true }
            let block = self.shown.blocks[position]
            guard !self.hiddenLive.contains(block.id), !self.folds.vacant.contains(block.id),
                  block.foldGroup.map({ self.folds.openFolds.contains($0) }) != false else { return true }
            if let receipts, taken.contains(block.messageID) || !receipts(block.messageID) || !block.isAnswer { return true }
            if case .attachment = block.kind {
                if receipts != nil { taken.insert(block.messageID) }
                else { parts.append(SeenPart(position: position, characters: 0..<self.lengths[position])) }
                return true
            }
            let offset = character - self.start(position)
            for line in fragment.textLineFragments {
                let bounds = line.typographicBounds
                if frame.minY + bounds.maxY > bottom + 1 { break }
                guard frame.minY + bounds.minY >= top - 1 else { continue }
                let first = offset + line.characterRange.location
                let end = min(self.lengths[position], offset + NSMaxRange(line.characterRange))
                guard first >= 0, first < end else { continue }
                if receipts != nil { taken.insert(block.messageID); break }
                if let last = parts.last, last.position == position, last.characters.upperBound == first {
                    parts[parts.count - 1].characters = last.characters.lowerBound..<end
                } else {
                    parts.append(SeenPart(position: position, characters: first..<end))
                }
            }
            return true
        }
        if hosting != nil {
            hostsOwed = false
            folds.needsPlacement = false
            placeHosted(hosts.frames, quotes: hosts.quotes)
        }
        return (parts, taken)
    }

    public func repliesOnScreen(above readingBottom: CGFloat, includingEnds: Bool = true,
                                eligible: @escaping (String) -> Bool = { _ in true }) -> ReplySight? {
        let hosts = viewport()
        var current = hosts
        current.bottom = readingBottom
        current.ends = includingEnds
        guard folds.needsSight || seen != current else { return nil }
        seen = current
        folds.needsSight = false
        let top = sightTop - 1, bottom = readingBottom + 1, originY = textOrigin.y
        var replies = ReplySight()
        let place = folds.needsPlacement || placed != hosts
        replies.visible = walk(above: readingBottom, hosting: place ? hosts : nil, receipts: eligible).ids
        guard includingEnds else { return replies }
        for id in replies.visible where live?.messageID != id {
            let last: TranscriptBlock?
            if let stretch {
                last = stretch.positions(ofMessage: id).reversed().lazy.map { stretch.paragraphs[$0].block }.first { $0.isAnswer }
            } else {
                last = shown.blocks.last { $0.messageID == id && $0.isAnswer }
            }
            guard let last, let position = index[last.id], !hiddenLive.contains(last.id), !folds.vacant.contains(last.id),
                let frame = blockFrame(position)?.offsetBy(dx: 0, dy: originY),
                frame.maxY > top, frame.maxY <= bottom, frame.minY >= top || frame.height > bottom - top else { continue }
            replies.ended.insert(id)
        }
        return replies
    }
}

extension TranscriptBlock {
    public var isAnswer: Bool {
        guard role == "assistant", foldGroup == nil else { return false }
        switch kind {
        case .reply, .heading, .quote, .listItem, .code: return source.contains { !$0.isWhitespace }
        case .attachment(.table), .attachment(.image), .attachment(.images), .attachment(.voice), .attachment(.file),
             .attachment(.view), .attachment(.shown): return true
        case .attachment, .user, .foldHeadline, .foldDetail, .gap, .hand, .change: return false
        }
    }
}
