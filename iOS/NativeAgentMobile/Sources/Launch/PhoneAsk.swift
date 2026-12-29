import NativeAgentShared
import UIKit
// Blueprint: | `PhoneAsk.swift` | The line said before iOS's own dialog for notifications, the microphone and the camera: what the permission is for and that iOS asks next, one button, once a launch, over whatever is on screen |

enum PhoneAsk {
    case notifications, voice, camera

    @MainActor private static var said: [PhoneAsk: Task<Void, Never>] = [:]

    private var line: (title: String, words: String) {
        switch self {
        case .notifications: ("So I can reach you", "I'll let you know when I've answered, or when I need your yes. iOS asks you next.")
        case .voice: ("So we can talk", "I listen while the voice key is on and turn your words into text on this \(PhoneDevice.name). iOS asks you next.")
        case .camera: ("So you can show me", "I get only the photo you take and send. iOS asks you next.")
        }
    }

    @MainActor func say() async {
        let saying = Self.said[self] ?? Task { await Self.show(line.title, line.words) }
        Self.said[self] = saying
        await saying.value
    }

    @MainActor private static func show(_ title: String, _ words: String) async {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else { return }
        let window = UIWindow(windowScene: scene), host = UIViewController()
        window.windowLevel = .alert
        window.rootViewController = host
        window.isHidden = false
        await withCheckedContinuation { (told: CheckedContinuation<Void, Never>) in
            let alert = UIAlertController(title: title, message: words, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Continue", style: .default) { _ in told.resume() })
            host.present(alert, animated: true)
        }
        window.isHidden = true
    }
}
