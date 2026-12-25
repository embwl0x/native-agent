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
        var visible = visibleReplies(above: bottom + 1)
        let ids = shown.blocks[viewportPositions].compactMap { block -> String? in
            let id = block.messageID
            guard id != live?.messageID, visible.remove(id) != nil, eligible(id) else { return nil }
            return id
        }
        return ids.enumerated().map { index, id in
            (id, ids.count == 1 ? "Read reply aloud" : "Read reply \(index + 1) of \(ids.count) aloud")
        }
    }

    private func visibleReplies(above bottom: CGFloat) -> Set<String> {
        guard let viewport = layout.textViewportLayoutController.viewportRange else { return [] }
        let top = readingTop - 1, originY = textOrigin.y
        var visible = Set<String>()
        _ = layout.enumerateTextLayoutFragments(from: viewport.location, options: []) { fragment in
            let place = fragment.rangeInElement.location, frame = fragment.layoutFragmentFrame.offsetBy(dx: 0, dy: originY)
            guard place.compare(viewport.endLocation) == .orderedAscending, frame.minY < bottom else { return false }
            let character = self.content.offset(from: self.content.documentRange.location, to: place)
            guard frame.maxY > top, let position = self.block(atCharacter: character), self.shown.blocks.indices.contains(position) else { return true }
            let block = self.shown.blocks[position]
            guard !visible.contains(block.messageID), !self.hiddenLive.contains(block.id) else { return true }
            if block.isAnswer(lineVisible: fragment.textLineFragments.contains {
                frame.minY + $0.typographicBounds.minY >= top && frame.minY + $0.typographicBounds.maxY <= bottom
            }) { visible.insert(block.messageID) }
            return true
        }
        return visible
    }

    public func repliesOnScreen(above readingBottom: CGFloat) -> ReplySight {
        let top = readingTop - 1, bottom = readingBottom + 1, originY = textOrigin.y
        var replies = ReplySight()
        replies.visible = visibleReplies(above: bottom)
        for id in replies.visible where live?.messageID != id {
            let last: TranscriptBlock?
            if let stretch {
                last = stretch.positions(ofMessage: id).reversed().lazy.map { stretch.paragraphs[$0].block }.first { $0.isAnswer(lineVisible: true) }
            } else {
                last = shown.blocks.last { $0.messageID == id && $0.isAnswer(lineVisible: true) }
            }
            guard let last, let position = index[last.id], !hiddenLive.contains(last.id),
                let frame = blockFrame(position)?.offsetBy(dx: 0, dy: originY),
                frame.maxY > top, frame.maxY <= bottom, frame.minY >= top || frame.height > bottom - top else { continue }
            replies.ended.insert(id)
        }
        return replies
    }
}

private extension TranscriptBlock {
    func isAnswer(lineVisible: @autoclosure () -> Bool) -> Bool {
        guard role == "assistant", foldGroup == nil else { return false }
        switch kind {
        case .reply, .heading, .quote, .listItem, .code: return source.contains { !$0.isWhitespace } && lineVisible()
        case .attachment(.table), .attachment(.image), .attachment(.images), .attachment(.voice), .attachment(.file),
             .attachment(.view), .attachment(.shown): return true
        case .attachment, .user, .foldHeadline, .foldDetail, .gap, .hand, .change: return false
        }
    }
}
