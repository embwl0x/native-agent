import AppKit
import Darwin
import Dispatch
import Foundation
import NativeAgentShared
// Blueprint: | `FaceHitches.swift` | The window's record of each main run-loop pass longer than two frames while it is seen: how long, how much of it the thread worked rather than waited (`cpu`), what it waited on when that was most of it (`waited`: the processor, pages from disk, or another process or lock), whether it was handling or drawing (`stage`) and the event it was given (`event`), its page, key state, launch phase, whether a sheet's own motion ran inside it (`sheet`), the work it was doing, and what the user or the window was moving in it (`moving`: a pane or window moved, sized, gliding or appearing, a fold, a scroll), written to the link record off main |

@MainActor
final class FaceHitches {
    static let shared = FaceHitches()
    private static let hitch: UInt64 = 34_000_000
    private static let launch: UInt64 = 5_000_000_000
    private var observers: [CFRunLoopObserver] = []
    private var launched: UInt64 = 0
    private var began: Meter?
    private var drawing: UInt64?
    private var rested: UInt64 = 0
    private var sheet = false
    private var log: FaceLinkLog?
    private var held: [@Sendable () -> String] = []

    private struct Meter {
        var at = DispatchTime.now().uptimeNanoseconds
        var cpu = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        var queued: Int64 = 0
        var paging: Int64 = 0

        init() {
            var usage = rusage_info_v6()
            let read = unsafe withUnsafeMutablePointer(to: &usage) { usage in
                unsafe usage.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { unsafe proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0) }
            }
            guard read == 0 else { return }
            queued = Int64(bitPattern: usage.ri_runnable_time &- usage.ri_user_time &- usage.ri_system_time)
            paging = Int64(bitPattern: usage.ri_page_wait_time_mach)
        }
    }

    private static let timebase: (numer: UInt64, denom: UInt64) = {
        var base = mach_timebase_info_data_t()
        guard unsafe mach_timebase_info(&base) == KERN_SUCCESS, base.denom > 0 else { return (1, 1) }
        return (UInt64(base.numer), UInt64(base.denom))
    }()

    private static func nanoseconds(from start: Int64, to end: Int64) -> UInt64 {
        UInt64(max(0, end &- start)) * timebase.numer / timebase.denom
    }

    func install() {
        guard observers.isEmpty else { return }
        let start = Meter()
        launched = start.at
        began = start
        FaceLinkLog.during = .opening
        let wake = CFRunLoopObserverCreateWithHandler(kCFAllocatorDefault, CFRunLoopActivity.afterWaiting.rawValue, true, .min) { _, _ in
            MainActor.assumeIsolated { FaceHitches.shared.woke() }
        }
        let draw = CFRunLoopObserverCreateWithHandler(kCFAllocatorDefault, CFRunLoopActivity.beforeWaiting.rawValue, true, .min) { _, _ in
            MainActor.assumeIsolated { FaceHitches.shared.drawing = DispatchTime.now().uptimeNanoseconds }
        }
        let rest = CFRunLoopObserverCreateWithHandler(kCFAllocatorDefault, CFRunLoopActivity.beforeWaiting.rawValue, true, .max) { _, _ in
            MainActor.assumeIsolated { FaceHitches.shared.resting() }
        }
        for name in [NSWindow.willBeginSheetNotification, NSWindow.didEndSheetNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { _ in
                MainActor.assumeIsolated { FaceHitches.shared.sheet = true }
            }
        }
        for (name, moving) in [(NSScrollView.didLiveScrollNotification, FaceLinkLog.Moving.scroll), (NSWindow.didResizeNotification, .size),
                               (NSWindow.didMoveNotification, .move)] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { _ in
                MainActor.assumeIsolated { FaceLinkLog.moves(moving) }
            }
        }
        for observer in [wake, draw, rest].compactMap({ $0 }) {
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
        began = Meter()
        drawing = nil
        FaceLinkLog.passBegins()
        sheet = false
    }

    private func resting() {
        guard let began else { return }
        self.began = nil
        let now = DispatchTime.now().uptimeNanoseconds, before = rested
        rested = now
        guard now - began.at > Self.hitch, !NSApp.isHidden,
              NSApp.windows.contains(where: { $0.isVisible && $0.occlusionState.contains(.visible) }) else { return }
        let end = Meter(), worked = end.cpu - began.cpu
        let ms = (now - began.at) / 1_000_000, cpu = worked / 1_000_000
        let waited = Self.waited(from: began, to: end, worked: worked)
        let stage = drawing.map { now - $0 > $0 - began.at } == true ? "drawing" : "handling"
        let event = NSApp.currentEvent.flatMap { $0.timestamp * 1_000_000_000 >= Double(before) ? " event=\($0.type.rawValue)" : nil } ?? ""
        let page = TurnSecretRedactor.redactText(ApplicationLifetime.shared.visiblePageID ?? "none")
        let key = NSApp.keyWindow != nil
        let phase = (now - launched < Self.launch ? " phase=launch" : "") + (sheet ? " sheet" : "")
        let during = FaceLinkLog.during, moving = FaceLinkLog.moving.map { " moving=" + $0.rawValue } ?? ""
        let line: @Sendable () -> String = { "hitch ms=\(ms) cpu=\(cpu)\(waited) stage=\(stage)\(event) page=\(page) key=\(key)\(phase)\(moving) during=" + FaceLinkLog.work(during) }
        if let log { log.record(line) } else if held.count < 32 { held.append(line) }
    }

    private static func waited(from start: Meter, to end: Meter, worked: UInt64) -> String {
        let wall = end.at - start.at
        guard worked * 2 < wall else { return "" }
        let half = (wall - worked) / 2
        if nanoseconds(from: start.paging, to: end.paging) > half { return " waited=disk" }
        return nanoseconds(from: start.queued, to: end.queued) > half ? " waited=processor" : " waited=another"
    }
}
