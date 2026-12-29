import Foundation
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif
// Blueprint: | `TranscriptReaderCore+Stretch.swift` | The part of the conversation the text document holds: formed around what the reader seeks, their place or the newest words, slid a step at a time as they move and never while the page is hidden (`isSeen`), never across rows that are missing, which it says it nears, widened for a command that needs more and saying whether it got it, kept while words are selected but for a far jump, which lets the selection go instead of joining the two, the whole conversation while the reader's window asks for all of it |

extension TranscriptReaderCore {
    public var holdsStart: Bool { stretch?.reachesStart ?? true }
    public var holdsEnd: Bool { stretch?.reachesEnd ?? true }
    public var knownBlocks: [TranscriptBlock] { stretch?.paragraphs.map(\.block) ?? shown.blocks }
    public var knownMessageIDs: Set<String> { stretch?.messageIDs ?? Set(shown.blocks.lazy.map(\.messageID)) }
    public var oldestKnown: TranscriptBlock? { stretch?.paragraphs.first?.block ?? shown.blocks.first }
    public var newestKnown: TranscriptBlock? { stretch?.paragraphs.last?.block ?? shown.blocks.last }

    public func knows(_ id: String) -> Bool { stretch?.knows(id) ?? (index[id] != nil) }

    public func paragraph(ofMessage id: String) -> Int? { stretch?.positions(ofMessage: id).first }

    public func knowsMessage(_ id: String) -> Bool {
        stretch.map { !$0.positions(ofMessage: id).isEmpty } ?? shown.blocks.contains { $0.messageID == id }
    }

    public var missesStart: Bool { stretch?.joints.first?.at == 0 }

    public var joints: [(joint: TranscriptJoint, up: Bool)] {
        guard let stretch else { return [] }
        let base = stretch.held.lowerBound, seen = viewportBand(wide: false) ?? 0..<shown.blocks.count
        return stretch.near((base + seen.lowerBound)..<(base + seen.upperBound), open: folds.openFolds)
    }

    public func oldestKnown(with message: String) -> TranscriptBlock? {
        guard let stretch, let position = stretch.positions(ofMessage: message).first else { return oldestKnown }
        return stretch.paragraphs[stretch.segment(of: position).lowerBound].block
    }

    public var owesSlide: Bool { nextStretch() != nil }

    public func slide() -> Bool {
        guard nextStretch() != nil else { return false }
        moving { layout.textViewportLayoutController.layoutViewport() }
        guard let next = nextStretch() else { return false }
        return hold(next)
    }

    public func knownBlocks(ofMessage id: String) -> [TranscriptBlock] {
        guard let stretch else { return shown.blocks.filter { $0.messageID == id } }
        return stretch.positions(ofMessage: id).map { stretch.paragraphs[$0].block }
    }

    public func knownWords(from first: String, through last: String) -> String? {
        guard let stretch, let from = stretch.positions(ofMessage: first).first, let to = stretch.positions(ofMessage: last).last, from <= to,
              stretch.segment(of: from).contains(to) else { return nil }
        let paragraphs = stretch.paragraphs[from...to]
        var said = [TranscriptSaid.text(of: paragraphs.map(\.block))] + paragraphs.map { String($0.body.characters) }
        if let live, live.messageID == first || live.messageID == last { said.append(live.target) }
        return said.joined(separator: "\u{2029}")
    }

    public func knownBlock(_ id: String) -> TranscriptBlock? {
        guard let stretch else { return index[id].map { shown.blocks[$0] } }
        return stretch.position(of: id).map { stretch.paragraphs[$0].block }
    }

    public func block(standingFor id: String) -> TranscriptBlock? {
        guard let block = knownBlock(id) else { return nil }
        guard let group = block.foldGroup, !folds.openFolds.contains(group) else { return block }
        return knownBlocks(ofMessage: group).first {
            if case .foldHeadline = $0.kind { return true }
            return false
        }
    }

    @discardableResult
    public func holdBlock(_ id: String) -> Bool {
        if index[id] != nil { return true }
        guard let stretch, let position = stretch.position(of: id) else { return false }
        return take(stretch.around(position, open: folds.openFolds), in: stretch)
    }

    @discardableResult
    public func holdMessage(_ id: String, saying passage: String? = nil) -> Bool {
        guard let stretch else { return knowsMessage(id) }
        let said = stretch.positions(ofMessage: id)
        guard let first = said.first else { return false }
        var position = first
        if let words = passage.flatMap(FindWords.init) {
            position = said.first { words.first(in: String(stretch.paragraphs[$0].body.characters)) != nil } ?? first
        }
        return stretch.held.contains(position) || take(stretch.around(position, open: folds.openFolds), in: stretch)
    }

    @discardableResult
    public func holdWholeMessage(_ id: String) -> Bool {
        guard let stretch else { return knowsMessage(id) }
        let said = stretch.positions(ofMessage: id)
        guard let first = said.first, let last = said.last else { return false }
        guard stretch.segment(of: first).contains(stretch.held.lowerBound) else { return take(first..<(last + 1), in: stretch) }
        return hold(min(first, stretch.held.lowerBound)..<max(last + 1, stretch.held.upperBound))
    }

    @discardableResult
    public func holdStart() -> Bool {
        guard let stretch, !stretch.reachesStart else { return true }
        return take(stretch.around(0, open: folds.openFolds), in: stretch)
    }

    @discardableResult
    public func holdLatest() -> Bool {
        guard let stretch, !stretch.reachesEnd else { return true }
        return take(stretch.around(stretch.paragraphs.count, open: folds.openFolds), in: stretch)
    }

    @discardableResult
    public func holdAll() -> Bool {
        guard let stretch else { return true }
        return hold(stretch.segment(of: stretch.held.lowerBound))
    }

    func stretchTarget(through edits: [TranscriptParagraphEdit], in stretch: TranscriptStretch) -> Range<Int> {
        let open = folds.openFolds, reach = stretch.moved(through: edits)
        let moved = reach.clamped(to: stretch.segment(of: following ? stretch.paragraphs.count : reach.lowerBound))
        let target = self.target(for: moved, in: stretch, open: open)
        return holdsConversation ? stretch.segment(of: min(target.lowerBound, max(0, stretch.paragraphs.count - 1))) : target
    }

    private func target(for moved: Range<Int>, in stretch: TranscriptStretch, open: Set<String>) -> Range<Int> {
        guard pendingOpen || moved.isEmpty || !(keepsHeld || stretch.isBounded(moved, open: open)) else { return moved }
        let found: Int? = switch sought {
        case .message(let id)?: stretch.positions(ofMessage: id).first
        case .paragraph(let id)?: stretch.position(of: id)
        case nil: nil
        }
        if let found { return stretch.around(found, open: open) }
        if pendingOpen || following { return stretch.around(stretch.paragraphs.count, open: open) }
        if let place = standingPlace(), let position = stretch.position(of: place.id) {
            return stretch.around(position, open: open)
        }
        return moved.isEmpty ? stretch.around(moved.lowerBound, open: open) : moved
    }

    private func take(_ target: Range<Int>, in stretch: TranscriptStretch) -> Bool {
        hold(joined(target, in: stretch))
    }

    func joined(_ target: Range<Int>, in stretch: TranscriptStretch) -> Range<Int> {
        let segment = stretch.segment(of: min(target.lowerBound, max(0, stretch.paragraphs.count - 1)))
        guard !holdsConversation else { return segment }
        guard keepsHeld else { return target }
        guard segment.contains(stretch.held.lowerBound), target.lowerBound <= stretch.held.upperBound, target.upperBound >= stretch.held.lowerBound else {
            letGoSelection()
            return target
        }
        return min(target.lowerBound, stretch.held.lowerBound)..<max(target.upperBound, stretch.held.upperBound)
    }

    private func nextStretch() -> Range<Int>? {
        guard let stretch, !pendingOpen, !holdsConversation, let seen = viewportBand(wide: false), !seen.isEmpty else { return nil }
        let base = stretch.held.lowerBound
        return stretch.next(seen: (base + seen.lowerBound)..<(base + seen.upperBound), open: folds.openFolds) { keepsHeld }
    }
}
