import AppKit
import Dispatch
import Foundation
import NativeAgentShared
// Blueprint: | `FaceHitches.swift` | The window's record of each main run-loop pass busy past two frames while it is seen: how long, its page, key state, launch phase, whether a sheet's own motion ran inside it (`sheet`) and the work it was doing, written to the link record off main |

@MainActor
final class FaceHitches {
    static let shared = FaceHitches()
    private static let hitch: UInt64 = 34_000_000
    private static let launch: UInt64 = 5_000_000_000
    private var observers: [CFRunLoopObserver] = []
    private var launched: UInt64 = 0
    private var began: UInt64?
    private var sheet = false
    private var log: FaceLinkLog?
    private var held: [@Sendable () -> String] = []

    func install() {
        guard observers.isEmpty else { return }
        launched = DispatchTime.now().uptimeNanoseconds
        began = launched
        let wake = CFRunLoopObserverCreateWithHandler(kCFAllocatorDefault, CFRunLoopActivity.afterWaiting.rawValue, true, .min) { _, _ in
            MainActor.assumeIsolated { FaceHitches.shared.woke() }
        }
        let rest = CFRunLoopObserverCreateWithHandler(kCFAllocatorDefault, CFRunLoopActivity.beforeWaiting.rawValue, true, .max) { _, _ in
            MainActor.assumeIsolated { FaceHitches.shared.resting() }
        }
        for name in [NSWindow.willBeginSheetNotification, NSWindow.didEndSheetNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { _ in
                MainActor.assumeIsolated { FaceHitches.shared.sheet = true }
            }
        }
        for observer in [wake, rest].compactMap({ $0 }) {
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
            observers.append(observer)
        }
    }

    func attach(_ log: FaceLinkLog) {
        self.log = log
        for line in held { log.record(line) }
        held = []
    }

    private func woke() {
        began = DispatchTime.now().uptimeNanoseconds
        FaceLinkLog.during = nil
        sheet = false
    }

    private func resting() {
        guard let began else { return }
        self.began = nil
        let now = DispatchTime.now().uptimeNanoseconds
        guard now - began > Self.hitch, !NSApp.isHidden,
              NSApp.windows.contains(where: { $0.isVisible && $0.occlusionState.contains(.visible) }) else { return }
        let ms = (now - began) / 1_000_000
        let page = ApplicationLifetime.shared.visiblePageID ?? "none"
        let key = NSApp.keyWindow != nil
        let phase = (now - launched < Self.launch ? " phase=launch" : "") + (sheet ? " sheet" : "")
        let during = FaceLinkLog.during
        let line: @Sendable () -> String = { "hitch ms=\(ms) page=\(page) key=\(key)\(phase) during=" + FaceLinkLog.work(during) }
        if let log { log.record(line) } else if held.count < 32 { held.append(line) }
    }
}
