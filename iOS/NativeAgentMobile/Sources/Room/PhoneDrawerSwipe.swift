import NativeAgentShared
import SwiftUI
import UIKit
// Blueprint: | `PhoneDrawerSwipe.swift` | The swipe that brings the drawer under the finger and puts it away: sideways moves only, never over something that scrolls sideways itself, and never while words under it are selected |

struct PhoneDrawerSwipe: UIGestureRecognizerRepresentable {
    let opening: Bool

    static func travel(_ x: CGFloat) -> CGFloat { TranscriptDirection.rightToLeft ? -x : x }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator(opening: opening) }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        let room = PhoneRoom.shared
        let moved = Self.travel(pan.translation(in: pan.view?.window).x)
        switch pan.state {
        case .changed:
            room.drawerDrag = opening ? min(max(moved, 0), room.drawerWidth) : max(min(moved, 0), -room.drawerWidth)
        case .ended:
            let going = moved + Self.travel(pan.velocity(in: pan.view?.window).x) * 0.15
            room.slideDrawer(open: opening ? going > room.drawerWidth / 2 : going > -room.drawerWidth / 2)
        case .cancelled, .failed:
            room.slideDrawer(open: !opening)
        default: break
        }
    }

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        private let opening: Bool

        init(opening: Bool) { self.opening = opening }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer, let view = pan.view, !PhoneRoom.shared.showsDrawerColumn else { return false }
            let speed = pan.velocity(in: view)
            guard abs(speed.x) > abs(speed.y) * 1.4, opening == (PhoneDrawerSwipe.travel(speed.x) > 0) else { return false }
            var touched = view.hitTest(pan.location(in: view), with: nil)
            while let part = touched, part !== view {
                if let text = part as? UITextView, text.selectedRange.length > 0 { return false }
                if let scroll = part as? UIScrollView, scroll.isScrollEnabled, scroll.contentSize.width > scroll.bounds.width + 1 { return false }
                touched = part.superview
            }
            return true
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            (other.view as? UIScrollView)?.panGestureRecognizer === other
        }
    }
}
