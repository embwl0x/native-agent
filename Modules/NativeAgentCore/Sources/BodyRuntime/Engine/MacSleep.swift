import AppKit
import Foundation
import IOKit
import IOKit.pwr_mgt
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `MacSleep.swift` | The Mac going to sleep: open model requests end as offline, the goodbye goes out and only then is the Mac let go; at wake what waited goes on |

@MainActor
public final class MacSleep {
    public static let shared = MacSleep()

    private nonisolated static let mayItSleep: UInt32 = 0xE000_0270
    private nonisolated static let itSleeps: UInt32 = 0xE000_0280
    private var root: io_connect_t = 0
    private var goodbye: (@MainActor () async -> Void)?
    private var waking: (any NSObjectProtocol)?

    private init() {}

    public func watch(_ goodbye: @escaping @MainActor () async -> Void) {
        guard root == 0 else { return }
        self.goodbye = goodbye
        var port: IONotificationPortRef?
        var notifier: io_object_t = 0
        root = unsafe IORegisterForSystemPower(nil, &port, macPowerChanged, &notifier)
        guard root != 0, let port = unsafe port else {
            ModuleLog.app("[sleep] macOS did not register the app for sleep; no goodbye before it")
            return
        }
        unsafe IONotificationPortSetDispatchQueue(port, .main)
        waking = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { _ in NetworkSense.wakes() }
    }

    fileprivate func heard(_ message: UInt32, id: Int) {
        switch message {
        case Self.mayItSleep: _ = IOAllowPowerChange(root, id)
        case Self.itSleeps:
            NetworkSense.sleeps()
            Task {
                await goodbye?()
                _ = IOAllowPowerChange(root, id)
            }
        default: break
        }
    }
}

private func macPowerChanged(_ context: UnsafeMutableRawPointer?, _ service: io_service_t, _ message: UInt32,
                             _ argument: UnsafeMutableRawPointer?) {
    let id = unsafe Int(bitPattern: argument)
    MainActor.assumeIsolated { MacSleep.shared.heard(message, id: id) }
}
