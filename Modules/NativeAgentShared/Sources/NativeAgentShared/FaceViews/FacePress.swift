import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
import UIKit.UIGestureRecognizerSubclass
#endif

// Blueprint: | `FacePress.swift` | `FacePress`: whether a finger or the pointer is pressing on what a face draws, and what waits for it to let go: on the phone a recognizer on the list that only listens (it never wins, delays or cancels a touch); on the Mac the pointer over the face with a button down, looked at as the main run loop comes to rest and only while something waits |

@MainActor final class FacePress {
    private var waiting: [ObjectIdentifier: @MainActor () -> Void] = [:]
    #if os(macOS)
    var over = false
    var isDown: Bool { over && NSEvent.pressedMouseButtons != 0 }
    private var watching = false
    #else
    var isDown = false { didSet { if oldValue, !isDown { letGo() } } }
    #endif

    func wait(_ thing: AnyObject, then act: @escaping @MainActor () -> Void) {
        waiting[ObjectIdentifier(thing)] = act
        #if os(macOS)
        watch()
        #endif
    }

    private func letGo() {
        let due = waiting.values
        waiting = [:]
        for act in due { act() }
    }

    #if os(macOS)
    private func watch() {
        guard !watching else { return }
        watching = true
        let rest = CFRunLoopObserverCreateWithHandler(kCFAllocatorDefault, CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { [weak self] observer, _ in
            let over = MainActor.assumeIsolated { () -> Bool in
                guard NSEvent.pressedMouseButtons == 0 else { return false }
                self?.watching = false
                self?.letGo()
                return true
            }
            if over, let observer { CFRunLoopObserverInvalidate(observer) }
        }
        if let rest { CFRunLoopAddObserver(CFRunLoopGetMain(), rest, .defaultMode) }
    }
    #endif
}

struct FaceUnderPress: ViewModifier {
    let press: FacePress

    func body(content: Content) -> some View {
        #if os(macOS)
        content.onHover { press.over = $0 }
        #else
        content
        #endif
    }
}

#if os(iOS)
struct FaceTouch: UIGestureRecognizerRepresentable {
    let press: FacePress

    final class Recognizer: UIGestureRecognizer {
        var press: FacePress?

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) { press?.isDown = true }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { lift(event) }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { lift(event) }

        override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }

        override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }

        override func reset() {
            super.reset()
            press?.isDown = false
        }

        private func lift(_ event: UIEvent) {
            guard event.touches(for: self)?.contains(where: { $0.phase != .ended && $0.phase != .cancelled }) != true else { return }
            state = .failed
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) {}

    func makeUIGestureRecognizer(context: Context) -> Recognizer {
        let recognizer = Recognizer()
        recognizer.cancelsTouchesInView = false
        recognizer.delaysTouchesBegan = false
        recognizer.delaysTouchesEnded = false
        recognizer.press = press
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: Recognizer, context: Context) { recognizer.press = press }
}
#endif
