import NativeAgentShared
import UIKit
// Blueprint: | `MobileTranscriptController+Standing.swift` | Opening at the first unread answer once, holding a reader's place and reporting which saved replies appeared and which ends the user reached. |

extension MobileTranscriptController {
    private var hasStood: Bool {
        guard let handle, let key = sessionKey else { return false }
        return switch stands {
        case .nowhere?: handle.isStanding(at: nil, in: key)
        case .nothingCame(let since)?: handle.isStanding(at: since, in: key)
        case .line(let since, _)?: handle.isStanding(at: since, in: key) && !handle.owesStanding
        case .missing?, nil: false
        }
    }

    func settleStanding() {
        guard !pendingOpen, let handle, handle.owesStanding, handle.sought == nil else { return reportRead() }
        standWhereRead()
        didMove()
        placeHostedViews()
    }

    func standWhereRead() {
        guard !pendingOpen, !textView.isTracking, let handle, handle.sought == nil, handle.owesStanding, let key = sessionKey,
              let stands else { return }
        let block: String?
        switch stands {
        case .line(let since, let id) where handle.isStanding(at: since, in: key):
            block = id == since.first ? shown.blocks.first { $0.messageID == id }?.id : id
        case .nothingCame(let since) where handle.isStanding(at: since, in: key) && ChatStore.shared.transcriptPage.hasNewer:
            block = shown.blocks.last { $0.messageID == since.message }?.id
        default: return
        }
        guard let block, let line = index[block] else { return }
        handle.owesStanding = false
        following = false
        moving {
            willRestorePlace()
            let place = Place(block: line, id: block, character: 0, offset: textView.bounds.height / 3)
            for _ in 0..<2 {
                restore(place, at: line)
                layout.textViewportLayoutController.layoutViewport()
            }
        }
        following = reachesEnd ?? false
    }

    func reportRead(engaged: Bool = false, through bottom: CGFloat? = nil) {
        guard !pendingOpen, !readerHolds, !selfMoving, hasStood, let handle, handle.sought == nil,
              isSeen, isPainted, let session = sessionKey, session == ChatStore.inFront, !ChatSample.isOn else { return }
        if let pending = PhoneDestinations.shared.pending, pending.conversation == session, pending.message != nil { return }
        let sight = repliesOnScreen(above: min(readingBottom, bottom ?? .greatestFiniteMagnitude))
        let visible = Set(sight.visible.compactMap { readMarks[$0]?.savedID })
        let ended: Set<String> = engaged ? Set(sight.ended.compactMap { readMarks[$0]?.complete == true ? readMarks[$0]?.savedID : nil }) : []
        ConversationShelf.shared.drew(visible, ended: ended, in: session)
    }
}
