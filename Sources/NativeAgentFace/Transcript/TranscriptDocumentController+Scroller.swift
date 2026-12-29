import AppKit
import CoreGraphics
import Foundation
import NativeAgentShared
// Blueprint: | `TranscriptDocumentController+Scroller.swift` | The scroller over the whole conversation: shows where the reader is in all of it, and takes them to the place its thumb is put on, once the rows round that place are here when they were not, and says the day that place is in |

extension TranscriptDocumentController {
    private var documentHeight: CGFloat {
        textView.frame.height + restingTop + scrollView.contentInsets.bottom
    }

    func showScroller() {
        guard let scroller = scrollView.verticalScroller as? TranscriptScroller, !scroller.inHand, unreadRow == nil else { return }
        let reading = conversationReading(top: readingTop, document: documentHeight, viewport: clip.bounds.height)
        scroller.show(value: reading.value, proportion: reading.proportion)
    }

    func seek(to value: Double) {
        guard !pendingOpen else { return }
        chooseDestination()
        go(to: conversationPlace(at: value, document: documentHeight, viewport: clip.bounds.height))
    }

    func day(at value: Double) -> Date? {
        guard !pendingOpen else { return nil }
        return day(at: conversationPlace(at: value, document: documentHeight, viewport: clip.bounds.height))
    }

    func reachUnread() {
        guard let row = unreadRow, !pendingOpen, isDrawnWhole, let rows = held?.rows(from: row) else { return }
        guard let position = rows.lazy.compactMap({ self.paragraph(ofMessage: $0.id) }).first else { unreadRow = nil; return showScroller() }
        unreadRow = nil
        go(to: .paragraph(position, part: 0))
    }

    private func go(to place: TranscriptConversationPlace) {
        if case .unread(let row) = place {
            unreadRow = row
            held?.reach(.row(row))
            return
        }
        readerMove {
            switch place {
            case .document(let top): scroll(toOriginY: top - restingTop)
            case .paragraph(let position, let part): stand(on: position, part: part)
            case .unread: break
            case .end: if holdLatest() { landAtEnd() }
            }
            layout.textViewportLayoutController.layoutViewport()
        }
    }

    private func stand(on position: Int, part: CGFloat) {
        guard let block = holdParagraph(position), let from = location(at: start(block)),
              let to = location(at: start(block) + lengths[block]), let range = NSTextRange(location: from, end: to) else { return }
        layout.ensureLayout(for: range)
        guard let frame = blockFrame(block) else { return }
        shiftScroll(by: frame.minY + part * frame.height + textView.textContainerOrigin.y - readingTop)
    }
}
