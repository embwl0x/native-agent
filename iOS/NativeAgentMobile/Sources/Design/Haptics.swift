import UIKit
// Blueprint: | `Haptics.swift` | Phone interaction and reply haptics scoped to capture state |

@MainActor
enum Haptics {
    static var isRecording: @MainActor () -> Bool = { false }
    static func send() {
        guard !isRecording(), !TalkModeController.shared.isPresented else { return }
        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.prepare()
        generator.impactOccurred()
    }

    static func replyFinalized() {
        guard !isRecording(), !TalkModeController.shared.isPresented else { return }
        let generator = UIImpactFeedbackGenerator(style: .soft)
        generator.prepare()
        generator.impactOccurred()
    }
}
