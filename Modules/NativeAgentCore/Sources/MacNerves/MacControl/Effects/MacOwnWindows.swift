// Blueprint: | `MacOwnWindows.swift` | `MacOwnWindows`: what the agent's own acts brought into being, each with the conversation it was made in: a window, held by window number through tab merges and title changes, is the agent's only when it appears in a process the act's input was delivered to, and windows shown at launch may be restored, except a sole confirmed document arrival. A window that first appears after input to the newly opened app belongs to the act; an app is the agent's when it was launched during an act that reached it; both are held until they are gone. `whose` says whose a window is, `standing` what of a conversation's is still there, with unsaved work marked; a window list that cannot be read never means gone |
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
    }

    enum Origin: Sendable {
        case agent
        case launched
    }

    static let shared = MacOwnWindows()
    static let arrivedKey = "own_window_arrived_pid"

    private struct Window: Sendable {
        let origin: Origin
        let session: String
    }

    private struct App: Sendable {
        let launched: Date
        let session: String
    }

    private struct Made: Sendable {
        var windows: [Int: Window] = [:]
        var apps: [Int32: App] = [:]
    }

    private let made = Mutex(Made())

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
            shown[number] = Shown(pid: pid, title: value[kCGWindowName as String] as? String ?? "")
        }
        return shown
    }

    final class Before: Sendable {
        let windows = MacOwnWindows.present()
        let delivered: [Int32: Int]
        let began = Date()
        private let landing = Mutex<(pid: Int32, windows: Set<Int>, deliveries: Int)?>(nil)

        init(context: MacOperationContext) { delivered = context.driver?.deliveries ?? [:] }

        func landed(_ pid: Int32, context: MacOperationContext) {
            guard let shown = MacOwnWindows.present(), let count = context.driver?.deliveries[pid] else { return }
            let numbers = Set(shown.keys)
            landing.withLock { $0 = (pid, numbers, count) }
        }

        func afterInput(_ number: Int, pid: Int32, deliveries: Int) -> Bool {
            landing.withLock { held in
                guard let held, held.pid == pid, deliveries > held.deliveries else { return false }
                return !held.windows.contains(number)
            }
        }
    }

    func settle(since start: Before, arrived: Int32?, session: String, context: MacOperationContext) {
        let counts = context.driver?.deliveries ?? [:]
        let delivered = Set(counts.filter { $0.value > start.delivered[$0.key, default: 0] }.keys)
        let launches = delivered.reduce(into: [Int32: Date]()) { $0[$1] = NSRunningApplication(processIdentifier: $1)?.launchDate }
        let after = start.windows == nil ? nil : Self.present()
        let opened = after?.filter { start.windows?[$0.key] == nil && delivered.contains($0.value.pid) } ?? [:]
        let arrivedWindows = opened.filter { $0.value.pid == arrived }.keys
        let arrivedWindow = arrivedWindows.count == 1 ? arrivedWindows.first : nil
        made.withLock { made in
            for (pid, launched) in launches where launched >= start.began { made.apps[pid] = App(launched: launched, session: session) }
            for (number, shown) in opened {
                guard let launched = launches[shown.pid] ?? (number == arrivedWindow ? start.began : nil) else { continue }
                let atLaunch = launched >= start.began && number != arrivedWindow
                    && !start.afterInput(number, pid: shown.pid, deliveries: counts[shown.pid, default: 0])
                made.windows[number] = Window(origin: atLaunch ? .launched : .agent, session: session)
            }
            if let after { made.windows = made.windows.filter { after[$0.key] != nil } }
        }
    }

    func whose(_ number: Int) -> String {
        switch made.withLock({ $0.windows[number]?.origin }) {
        case .agent?: "mine"
        case .launched?: "it came up with the app I opened, new or restored from before"
        case nil: "not known to be mine"
        }
    }

    struct Standing: Sendable {
        let app: String
        let opened: Bool
        let windows: [String]
    }

    func opened(_ pid: Int32) -> Bool {
        made.withLock { $0.apps[pid] }.map { Self.runs(pid, since: $0.launched) } ?? false
    }

    private static func runs(_ pid: Int32, since launched: Date) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return false }
        return app.launchDate == launched
    }

    func standing(session: String, context: MacOperationContext) -> [Standing]? {
        guard let present = Self.present() else { return nil }
        let held = made.withLock { made in
            made.windows = made.windows.filter { present[$0.key] != nil }
            made.apps = made.apps.filter { Self.runs($0.key, since: $0.value.launched) }
            return (windows: made.windows.filter { $0.value.session == session }.keys.sorted(),
                    apps: Set(made.apps.filter { $0.value.session == session }.keys))
        }
        return held.apps.union(held.windows.compactMap { present[$0]?.pid }).sorted().compactMap { pid in
            let windows = held.windows.filter { present[$0]?.pid == pid }
            let shown = windows.isEmpty ? [] : Self.shown(windows, pid: pid, present: present, context: context)
            guard held.apps.contains(pid) || !shown.isEmpty else { return nil }
            return Standing(app: NSRunningApplication(processIdentifier: pid)?.localizedName ?? "an app", opened: held.apps.contains(pid), windows: shown)
        }
    }

    private static func shown(_ numbers: [Int], pid: Int32, present: [Int: Shown], context: MacOperationContext) -> [String] {
        MacAXExecutionLane.sync {
            let listed = MacWindowSurface.listed(pid, context).map { windows in
                Dictionary(windows.compactMap { window in MacSeat.number(of: window.element).map { ($0, window.element) } }) { first, _ in first }
            }
            return numbers.compactMap { number in
                let window = listed?[number]
                guard window != nil || listed == nil || MacWindowStanding.onAnotherSpace(number) == true else { return nil }
                let title = window.flatMap { MacAXAttributeRead.copyString($0, kAXTitleAttribute, context: context) } ?? present[number]?.title ?? ""
                let name = title.isEmpty ? spoken(title) : "\"\(spoken(title))\""
                return name + (window.flatMap { MacWindowThing.marksEdits($0, context: context) } == true ? " (unsaved)" : "")
            }
        }
    }

    func titles(pid: Int32) -> [Origin: [String]] {
        guard let present = Self.present() else { return [:] }
        return made.withLock { $0.windows }.sorted { $0.key < $1.key }.reduce(into: [Origin: [String]]()) { titles, held in
            guard let shown = present[held.key], shown.pid == pid else { return }
            titles[held.value.origin, default: []].append(Self.spoken(shown.title))
        }
    }

    private static func spoken(_ title: String) -> String {
        guard !title.isEmpty else { return "a window with no readable title" }
        return MacScreenViewTextRedaction.redactedLegendString(title, valueChars: MacAXLimits.hardValueChars).stringValue
            ?? "(a protected title)"
    }
}
