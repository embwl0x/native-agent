import AppKit
// Blueprint: | `FaceAwake.swift` | `FaceAwake`: holds one activity while any window or HUD panel of the window process can be seen, so macOS never naps a HUD that is on screen behind another app |

@MainActor final class FaceAwake {
    static let shared = FaceAwake()
    private var activity: (any NSObjectProtocol)?
    private var observer: (any NSObjectProtocol)?

    func install() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.settle() }
        }
        settle()
    }

    private func settle() {
        let seen = NSApp.windows.contains { $0.isVisible && $0.occlusionState.contains(.visible) }
        if seen, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "On screen")
        } else if !seen, let held = activity {
            ProcessInfo.processInfo.endActivity(held)
            activity = nil
        }
    }
}
