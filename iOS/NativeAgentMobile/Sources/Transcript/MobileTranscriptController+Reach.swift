import CoreGraphics
import NativeAgentShared
import QuartzCore
import UIKit
// Blueprint: | `MobileTranscriptController+Reach.swift` | Going to the message a link names on the phone: a held passage returns to its own block and offset, a named row stands at the top of the page and lights briefly before the destination is let go |

extension MobileTranscriptController {
    func goToSought() {
        guard !selfMoving, let sought = handle?.sought, sought.session == sessionKey, !pendingOpen, isSeen, isPainted else { return }
        if let id = sought.destination {
            guard PhoneDestinations.shared.pending?.id == id else { handle?.endSeek(); return }
        }
        guard let position = shown.blocks.firstIndex(where: { $0.messageID == sought.message }) else {
            if !documentComplete, !hasPendingDocumentCommand, pageContains(sought.message) { withWholeDocument {} }
            return
        }
        if let held = sought.held {
            guard documentComplete || messages[sought.message] != nil else { return }
            if show(held) { handle?.endSeek() }
            else if documentComplete {
                handle?.endSeek()
                SystemToastCenter.shared.push(info: "I can’t find that passage here now.")
            } else if !hasPendingDocumentCommand { withWholeDocument {} }
            return
        }
        if sought.destination != nil, readMarks[sought.message] == nil { return }
        if let group = shown.blocks[position].foldGroup, !folds.openFolds.contains(group) { setFold(group, open: true) }
        guard let location = location(at: start(position)) else { return }
        following = false
        grown = false
        releaseLayoutPlace()
        moving {
            willRestorePlace()
            for _ in 0..<2 {
                layout.ensureLayout(for: NSTextRange(location: location))
                guard let top = layout.textLayoutFragment(for: location)?.layoutFragmentFrame.minY else { return }
                shiftScroll(by: top + textOrigin.y - readingTop - NativeAgentSpacing.xl)
                layout.textViewportLayoutController.layoutViewport()
            }
        }
        guard let frame = blockFrame(position)?.offsetBy(dx: textOrigin.x, dy: textOrigin.y) else { return }
        guard frame.minY < readingBottom, frame.maxY > readingTop else { return }
        if sought.destination == nil { following = reachesEnd ?? false }
        handle?.owesStanding = false
        handle?.endSeek()
        let light = UIView(frame: frame.insetBy(dx: -4, dy: -2))
        light.isUserInteractionEnabled = false
        light.backgroundColor = UIColor.label.withAlphaComponent(0.12)
        light.layer.cornerRadius = 8
        textView.addSubview(light)
        UIView.animate(withDuration: NativeAgentMotion.dimDuration, animations: { light.alpha = 0 }) { _ in light.removeFromSuperview() }
        didMove(engaged: true)
        placeHostedViews()
    }
}
