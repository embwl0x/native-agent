import CoreGraphics
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif
// Blueprint: | `TranscriptReaderCore+Answer.swift` | An answer holds still for its reader, except where the reader keeps the end (`holdsAnswers`, false in the HUD chat and on the phone while its user is writing): a new answer is followed as it grows until its first line reaches the top, where following stops and the rest goes on below; when all of it fits again, as when its window grew or a picture in it was taken out, following goes on; the reader's own move to the end follows that answer to its end |

extension TranscriptReaderCore {
    func meetAnswer(in edits: [TranscriptParagraphEdit]) {
        guard holdsAnswers, following, !pendingOpen else { return }
        let said = { (block: TranscriptBlock) in block.role == "user" || block.role == "assistant" }
        let newest = stretch.map { $0.paragraphs.lastIndex { said($0.block) } } ?? shown.blocks.lastIndex(where: said)
        guard let next = edits.filter({ $0.start + $0.removed > (newest ?? -1) }).flatMap(\.inserted).last(where: { said($0.block) })?.block,
              next.role == "assistant", next.messageID != answer, !knowsMessage(next.messageID) else { return }
        answer = next.messageID
    }

    public func stop(at top: CGFloat) -> CGFloat {
        guard holdsAnswers else { answer = nil; return top }
        guard let answer, let last = shown.blocks.lastIndex(where: { $0.messageID == answer }) else { return top }
        var first = last
        while first > 0, shown.blocks[first - 1].messageID == answer { first -= 1 }
        guard let from = location(at: start(first)), let range = NSTextRange(location: from, end: content.documentRange.endLocation) else { return top }
        layout.ensureLayout(for: range)
        guard let frame = layout.textLayoutFragment(for: from)?.layoutFragmentFrame else { return top }
        let line = frame.minY + textOrigin.y
        guard top - line > 1 else { return top }
        following = false
        return line
    }

    @discardableResult
    public func followAgain() -> Bool {
        guard answer != nil, !following, !pendingOpen, reachesEnd == true else { return false }
        following = true
        return !holdsScroll
    }
}
