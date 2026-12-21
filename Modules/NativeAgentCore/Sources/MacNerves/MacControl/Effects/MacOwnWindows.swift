// Blueprint: | `MacOwnWindows.swift` | `MacOwnWindows`: the windows the agent's own acts brought into being, held by window number for the app's life through tab merges and title changes: a window is the agent's only when it appears in a process the act's input was delivered to, and of unknown origin when that process was launched during the act and may have restored it, unless it is the one new window of a `mac.go` whose requested document arrived; an act that closes a shown window, titled or not, of a process it acted in says whose it was (the agent's, or not known); an unreadable or partial window inventory, or an acted process whose window list cannot be read, changes nothing; a window whose frame the acted app no longer lists is waited on through the acted apps' window-change notifications, all installed before the wait, since the act hears of a close while the window still animates out |
import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import Synchronization
import NativeAgentCore
import NativeAgentShared
import PersistenceCore

final class MacOwnWindows: Sendable {
    struct Shown: Sendable, Equatable {
        let pid: Int32
        let title: String
        let onScreen: Bool
        let frame: MacAXFrame
    }

    enum Origin: Sendable {
        case agent
        case unknown
    }

    static let shared = MacOwnWindows()
    static let arrivedKey = "own_window_arrived_pid"
    private let origins = Mutex<[Int: Origin]>([:])

    static func present() -> [Int: Shown]? {
        guard let raw = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else { return nil }
        var shown: [Int: Shown] = [:]
        for value in raw {
            guard let number = value[kCGWindowNumber as String] as? Int,
                  let pid = (value[kCGWindowOwnerPID as String] as? Int).map(Int32.init),
                  let layer = value[kCGWindowLayer as String] as? Int,
                  let bounds = value[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds) else { return nil }
            guard layer == 0, !PersonOnlyWindows.isOwnProcess(pid), rect.width >= 100, rect.height >= 60 else { continue }
            shown[number] = Shown(pid: pid, title: value[kCGWindowName as String] as? String ?? "",
                                  onScreen: value[kCGWindowIsOnscreen as String] as? Bool == true,
                                  frame: MacAXFrame(x: rect.minX, y: rect.minY, w: rect.width, h: rect.height))
        }
        return shown
    }

    struct Before: Sendable {
        let windows: [Int: Shown]?
        let delivered: [Int32: Int]
        let began: Date
    }

    static func before(context: MacOperationContext) -> Before {
        Before(windows: present(), delivered: context.driver?.deliveries ?? [:], began: Date())
    }

    private static func axFrames(_ pid: Int32, context: MacOperationContext) -> [MacAXFrame]? {
        MacAXExecutionLane.sync {
            guard let frames = try? MacAXAttributeRead.checkedElementArray(AXUIElementCreateApplication(pid), kAXWindowsAttribute, context: context)
                .map({ try MacAXAttributeRead.checkedFrame($0, context: context) }), !frames.contains(where: { $0 == nil }) else { return nil }
            return frames.compactMap { $0 }
        }
    }

    func settle(since start: Before, effects: any MacAXEffectObserverSource, activation: any MacAppActivationObserverSource,
                arrived: Int32? = nil, context: MacOperationContext) async -> String? {
        let delivered = (context.driver?.deliveries ?? [:]).filter { $0.value > start.delivered[$0.key, default: 0] }.keys
        guard !delivered.isEmpty, let before = start.windows, var after = Self.present() else { return nil }
        let listed = delivered.reduce(into: [Int32: [MacAXFrame]]()) { $0[$1] = Self.axFrames($1, context: context) }
        let acting = Set(listed.keys)
        let closing = before.filter { number, was in
            guard was.onScreen, let now = after[number], let frames = listed[was.pid] else { return false }
            return !frames.contains { MacAXWindowIdentity.rectsMatch($0, now.frame) }
        }
        let closingPids = Set(closing.values.map(\.pid))
        if let first = closingPids.first {
            let signals = MacWaitSignals(effects: effects, activation: activation, pid: first)
            let more = closingPids.subtracting([first]).compactMap { pid in
                effects.install(pid: pid, kinds: MacActClosedLoop.notificationKinds, onNotification: { signals.collector.record($0) })
            }
            defer {
                signals.stop()
                more.forEach { $0.stop() }
            }
            var unread = false
            _ = await macSettle("own_window_closed", signals: signals, patience: 0.5) {
                guard let now = Self.present() else {
                    unread = true
                    return true
                }
                after = now
                return closing.keys.allSatisfy { now[$0] == nil }
            }
            if unread { return nil }
        }
        let opened = after.filter { before[$0.key] == nil && acting.contains($0.value.pid) }
        let restoring = Set(opened.values.map(\.pid)).filter { pid in
            NSRunningApplication(processIdentifier: pid)?.launchDate.map { $0 < start.began } != true
        }
        let gone = before.filter { after[$0.key] == nil && $0.value.onScreen && acting.contains($0.value.pid) }
        let arrivedWindows = opened.filter { $0.value.pid == arrived }.keys
        let arrivedWindow = arrivedWindows.count == 1 ? arrivedWindows.first : nil
        let held = origins.withLock { origins in
            let held = origins
            for (number, shown) in opened { origins[number] = number != arrivedWindow && restoring.contains(shown.pid) ? .unknown : .agent }
            origins = origins.filter { after[$0.key] != nil }
            return held
        }
        guard !gone.isEmpty else { return nil }
        return "Closed: " + gone.sorted { $0.key < $1.key }.map { number, shown in
            "\"\(Self.spoken(shown.title))\" (\(Self.whose(held[number])))"
        }.joined(separator: ", ") + "."
    }

    private static func whose(_ origin: Origin?) -> String {
        switch origin {
        case .agent?: "you opened it"
        case .unknown?, nil: "not known whether you opened it"
        }
    }

    func titles(pid: Int32) -> [Origin: [String]] {
        guard let present = Self.present() else { return [:] }
        return origins.withLock { $0 }.sorted { $0.key < $1.key }.reduce(into: [Origin: [String]]()) { titles, held in
            guard let shown = present[held.key], shown.pid == pid else { return }
            titles[held.value, default: []].append(Self.spoken(shown.title))
        }
    }

    private static func spoken(_ title: String) -> String {
        guard !title.isEmpty else { return "a window with no readable title" }
        return MacScreenViewTextRedaction.redactedLegendString(title, valueChars: MacAXLimits.hardValueChars).stringValue
            ?? "(a protected title)"
    }
}
