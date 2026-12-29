import Foundation
import NativeAgentShared
import Observation
import UIKit
// Blueprint: | `PhoneLook.swift` | `PhoneLook`: the phone's saved color scheme and haze, the one place every view and setting reads them from and saves them to, with the scheme put on each window as it appears and on all of them when it changes, so whatever a window shows follows |

@MainActor @Observable
final class PhoneLook {
    static let shared = PhoneLook()

    private(set) var scheme = UserDefaults.standard.string(forKey: NativeAgentAppearance.storageKey) ?? NativeAgentAppearance.system.rawValue
    private(set) var haze = UserDefaults.standard.string(forKey: HazeColor.key) ?? HazeColor.defaultValue.rawValue
    @ObservationIgnored private var windows: (any NSObjectProtocol)?

    func follow() {
        windows = windows ?? NotificationCenter.default.addObserver(forName: UIWindow.didBecomeVisibleNotification, object: nil, queue: nil) { _ in
            MainActor.assumeIsolated { PhoneLook.shared.wear() }
        }
    }

    func save(scheme raw: String) {
        UserDefaults.standard.set(raw, forKey: NativeAgentAppearance.storageKey)
        scheme = raw
        wear()
    }

    func save(haze raw: String) {
        UserDefaults.standard.set(raw, forKey: HazeColor.key)
        haze = raw
    }

    private func wear() {
        let style = NativeAgentAppearance.resolved(scheme).style
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows where window.overrideUserInterfaceStyle != style { window.overrideUserInterfaceStyle = style }
        }
    }
}
