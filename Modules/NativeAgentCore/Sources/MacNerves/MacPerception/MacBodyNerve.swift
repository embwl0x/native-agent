import AppKit
import ApplicationServices
import CoreFoundation
import CoreGraphics
import Darwin
import Dispatch
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import Synchronization
import SenseCore
// Blueprint: | `MacBodyNerve.swift` | Shared Mac workspace edges, foreground focus and intervention attribution |

public final class MacBodyNerve: Sendable {
    package static let shared = MacBodyNerve()
    public static var lastWorkApp: NSRunningApplication? { shared.state.withLock { $0.lastWorkApp } }
    package let microphone = BodyFieldMicrophone()
    package var frontmostApplication: NSRunningApplication? {
        let front = NSWorkspace.shared.frontmostApplication
        guard PersonOnlyWindows.isOwnProcess(front?.pid),
              UserDefaults.standard.string(forKey: SimpleViewMode.key) == SimpleViewMode.hud,
              let work = state.withLock({ $0.lastWorkApp }), !work.isTerminated, !work.isHidden else { return front }
        return work
    }

    package enum Edge: NotificationCenter.AsyncMessage {
        package typealias Subject = MacBodyNerve

        package static func makeNotification(_ message: Self) -> Notification {
            Notification(name: name, object: nil, userInfo: ["edge": message])
        }

        package static func makeMessage(_ notification: Notification) -> Self? {
            notification.userInfo?["edge"] as? Self
        }

        case activated(pid_t?, bundle: String?, name: String?, agentDriven: Bool)
        case terminated(pid_t?, bundle: String?, agentDriven: Bool)
        case launched(pid_t, name: String?, regular: Bool, agentDriven: Bool)
        case workspace(agentDriven: Bool)
        case sleep, wake, sessionInactive, sessionActive, locked, unlocked
        case focus(pid_t, kind: String, agentDriven: Bool)
        case raised(pid_t, uptime: TimeInterval)
        case personInterrupted
        case changed(agentDriven: Bool)
        case sheet(pid_t, String)
    }

    package enum Focus: Sendable {
        case ready(unsupported: [String])
        case unavailable(String)
        case ended
    }

    private let events = NotificationCenter()
    package func listen(_ receive: @escaping @Sendable (Edge) -> Void) -> NSObjectProtocol {
        events.observeSynchronously(for: Edge.self, using: receive)
    }
    package func remove(_ token: NSObjectProtocol) { events.removeObserver(token) }
    func onTermination(of pid: pid_t, _ receive: @escaping @Sendable () -> Void) -> NotificationCenter.ObservationToken {
        events.addObserver(for: Edge.self) { edge in
            if case .terminated(let ended, _, _) = edge, ended == pid { receive() }
        }
    }
    private func send(_ edge: Edge) { events.post(edge) }
    func windowRaised(pid: pid_t) {
        if NSWorkspace.shared.frontmostApplication?.pid == pid {
            send(.raised(pid, uptime: ProcessInfo.processInfo.systemUptime))
        }
    }
    private struct State {
        var lastWorkApp: NSRunningApplication?
        var bodyPID: pid_t?
        var activityPID: pid_t?
        var worker: JointObserver?
        var failures: [pid_t: String] = [:]
        var reading: (fields: [String: JSONValue], titleObservedAt: Date?) = ([:], nil)
        var waiters: [UUID: AsyncStream<Void>.Continuation] = [:]
        var stopped = false

        mutating func retire() {
            worker?.stop()
            worker = nil
            reading = ([:], nil)
            finishWaiters()
        }

        mutating func finishWaiters() {
            let pending = waiters.values
            waiters.removeAll()
            for waiter in pending { waiter.finish() }
        }
    }

    private let state = Mutex(State())
    private let threads = DispatchGroup()
    private let tokens = Mutex([HeldHandle<(NotificationCenter, NSObjectProtocol)>]())
    private init() {
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didLaunchApplicationNotification,
                     NSWorkspace.didTerminateApplicationNotification, NSWorkspace.didHideApplicationNotification,
                     NSWorkspace.didUnhideApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification,
                     NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidResignActiveNotification,
                     NSWorkspace.sessionDidBecomeActiveNotification] {
            let token = workspace.addObserver(forName: name, object: nil, queue: nil) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                let pid = app?.pid
                let agentDriven = self?.workspaceAct(pid: pid, bundleURL: app?.bundleURL, notification: name) == true
                switch name {
                case NSWorkspace.didActivateApplicationNotification:
                    if let app, !PersonOnlyWindows.isOwnProcess(pid) {
                        self?.state.withLock { if !$0.stopped { $0.lastWorkApp = app } }
                    }
                    if let pid { self?.osEdge(pid) }
                    self?.send(.activated(pid, bundle: app?.bundleIdentifier, name: app?.localizedName, agentDriven: agentDriven))
                case NSWorkspace.didTerminateApplicationNotification:
                    if let pid {
                        self?.state.withLock { if $0.lastWorkApp?.pid == pid { $0.lastWorkApp = nil } }
                        self?.osEdge(pid)
                    }
                    self?.send(.terminated(pid, bundle: app?.bundleIdentifier, agentDriven: agentDriven))
                case NSWorkspace.didLaunchApplicationNotification:
                    if let pid { self?.send(.launched(pid, name: app?.localizedName, regular: app?.activationPolicy == .regular, agentDriven: agentDriven)) }
                case NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification:
                    self?.state.withLock { $0.lastWorkApp = nil }
                    self?.send(.sleep)
                case NSWorkspace.screensDidWakeNotification: self?.send(.wake)
                case NSWorkspace.didWakeNotification:
                    if CGDisplayIsAsleep(CGMainDisplayID()) == 0 { self?.send(.wake) }
                case NSWorkspace.sessionDidResignActiveNotification:
                    self?.state.withLock { $0.lastWorkApp = nil }
                    self?.send(.sessionInactive)
                case NSWorkspace.sessionDidBecomeActiveNotification: self?.send(.sessionActive)
                default: self?.send(.workspace(agentDriven: agentDriven))
                }
            }
            let held = HeldHandle((workspace as NotificationCenter, token))
            tokens.withLock { $0.append(held) }
        }
        let distributed = DistributedNotificationCenter.default()
        for name in ["com.apple.screenIsLocked", "com.apple.screenIsUnlocked"] {
            let token = distributed.addObserver(forName: .init(name), object: nil, queue: nil) { [weak self] _ in
                if name == "com.apple.screenIsLocked" { self?.state.withLock { $0.lastWorkApp = nil } }
                self?.observe(nil)
                self?.send(name == "com.apple.screenIsLocked" ? .locked : .unlocked)
            }
            let held = HeldHandle((distributed as NotificationCenter, token))
            tokens.withLock { $0.append(held) }
        }
        state.withLock { state in
            if let app = NSWorkspace.shared.frontmostApplication, !PersonOnlyWindows.isOwnProcess(app.pid) { state.lastWorkApp = app }
        }
    }

    private func osEdge(_ pid: pid_t) {
        let front = frontmostApplication?.pid
        state.withLock { state in
            state.failures[pid] = nil
            if state.worker?.pid == pid || state.worker?.pid != front {
                state.bodyPID = nil
                state.activityPID = nil
                state.retire()
            }
        }
    }

    package func explicit(_ pid: pid_t) async {
        let reading = observe(pid, retry: true)
        guard reading.fields["status"] == .string("reading") else { return }
        let id = UUID(), pair = AsyncStream<Void>.makeStream()
        state.withLock { state in
            if state.worker?.pid == pid, state.reading.fields["status"] == .string("reading") { state.waiters[id] = pair.continuation }
            else { pair.continuation.finish() }
        }
        for await _ in pair.stream {}
        state.withLock { state in _ = state.waiters.removeValue(forKey: id) }
    }

    @discardableResult
    package func observe(_ pid: pid_t?, retry: Bool = false, agentDriven: Bool = false) -> (fields: [String: JSONValue], titleObservedAt: Date?) {
        let front = frontmostApplication?.pid
        return state.withLock { state in
            if let pid, front != pid { return ([:], nil) }
            let previous = state.bodyPID
            state.bodyPID = pid
            if let pid, state.worker?.pid != pid { state.activityPID = nil; state.retire() }
            guard !state.stopped, let pid else {
                if state.activityPID == nil { state.retire() }
                else if previous != nil { state.reading = ([:], nil); state.finishWaiters(); state.worker?.bodyChanged() }
                return ([:], nil)
            }
            let failed = state.failures[pid]
            if let cause = failed {
                guard retry else { return (["status": .string("unavailable"), "cause": .string(cause)], nil) }
                state.failures[pid] = nil
                if state.worker?.focusUnavailable == true { state.retire() }
            }
            if state.worker == nil || previous != pid || failed != nil {
                let source = ensureWorker(&state, pid: pid, agentDriven: agentDriven)
                state.reading = (["status": .string("reading")], nil)
                source.bodyChanged()
            }
            return state.reading
        }
    }

    private func ensureWorker(_ state: inout State, pid: pid_t, agentDriven: Bool = false) -> JointObserver {
        if let worker = state.worker, worker.pid == pid { return worker }
        state.retire()
        let next = JointObserver(pid: pid, owner: self, agentDriven: agentDriven || isActing(pid: pid))
        state.worker = next
        threads.enter()
        Thread.detachNewThread { [threads] in
            defer { threads.leave() }
            next.run()
        }
        return next
    }

    package func captureFocus(_ pid: pid_t) async -> Focus {
        let front = NSWorkspace.shared.frontmostApplication?.pid
        let source: JointObserver? = state.withLock { state in
            guard !Task.isCancelled, !state.stopped, front == pid else { return nil }
            if let worker = state.worker, worker.pid == pid, worker.focusUnavailable { state.retire() }
            state.activityPID = pid
            if state.bodyPID != pid { state.bodyPID = nil }
            return ensureWorker(&state, pid: pid)
        }
        guard let source else { return .ended }
        let focus = await source.awaitFocus()
        return state.withLock { !Task.isCancelled && $0.worker === source && $0.activityPID == pid ? focus : .ended }
    }

    package func releaseFocus(_ pid: pid_t) {
        state.withLock { state in
            guard state.activityPID == pid else { return }
            state.activityPID = nil
            if state.bodyPID == nil { state.retire() }
        }
    }

    func wantsBody(_ source: JointObserver) -> Bool {
        state.withLock { state in state.worker === source && state.bodyPID == source.pid && state.failures[source.pid] == nil }
    }

    func focus(_ kind: String, source: JointObserver, agentDriven: Bool) {
        if state.withLock({ $0.worker === source && $0.activityPID == source.pid }) {
            send(.focus(source.pid, kind: kind, agentDriven: agentDriven))
        }
    }

    func published(_ value: [String: JSONValue], by source: JointObserver, agentDriven: Bool,
                               creationFailed: Bool = false, titleObservedAt: Date? = nil) {
        state.withLock { state in
            guard source === state.worker else { return }
            if creationFailed { state.failures[source.pid] = value["cause"]?.stringValue }
            guard state.bodyPID == source.pid, state.reading.fields != value else { return }
            state.reading = (value, titleObservedAt)
            state.finishWaiters()
            state.failures[source.pid] = value["cause"]?.stringValue
            send(.changed(agentDriven: agentDriven))
        }
    }

    package func stop() async {
        microphone.stop()
        state.withLock { state in
            state.stopped = true
            state.lastWorkApp = nil
            state.retire()
        }
        tokens.withLock { tokens in
            for held in tokens { held.value.0.removeObserver(held.value.1) }
            tokens.removeAll()
        }
        await withCheckedContinuation { done in threads.notify(queue: .global()) { done.resume() } }
    }

    package enum ExpectationKind: Sendable {
        case sheet, dismiss, activateOrRaise, elementOrSurface, hidInput
    }

    private enum Restoration { case requesting, requested }

    private struct Act {
        let id: String
        let consequences: ActConsequences?
        let window: MacAXNativeElementIdentity?
        var pid: pid_t?
        let bundleURL: URL?
        let number: Int?
        let background: Bool
        let seated: Bool
        let expect: ExpectationKind
        let began = ProcessInfo.processInfo.systemUptime
        var restoration: Restoration?
        var intervened: String?
        var sheetAppeared = false

        var holdsForeground: Bool { !background && intervened == nil && restoration != .requested }
        var awaitsSheet: Bool { !sheetAppeared && restoration != .requested }
        var suppresses: Bool { intervened == nil && (restoration != nil || !sheetAppeared || expect == .sheet) }

        var receipt: [String: JSONValue] {
            var fields: [String: JSONValue] = [:]
            fields["intervened"] = intervened.map(JSONValue.string)
            if sheetAppeared {
                fields["sheet_appeared"] = .bool(true)
                fields["modal_appeared"] = .bool(true)
                fields["modal"] = .object(["role": .string(kAXSheetRole)])
            }
            return fields
        }
    }
    private let acts = Mutex([UUID: Act]())

    package func isActing(pid: pid_t?, foregroundOnly: Bool = false) -> Bool {
        guard let pid else { return false }
        return acts.withLock { $0.values.contains { $0.pid == pid && $0.suppresses && (!foregroundOnly || !$0.background) } }
    }

    package var hasActiveForegroundScope: Bool {
        acts.withLock { $0.values.contains(where: \.holdsForeground) }
    }

    func notePersonInput() {
        let interrupted = acts.withLock { acts in
            var interrupted = false
            for (id, act) in acts where act.holdsForeground || act.restoration == .requested {
                if act.restoration == .requested { acts[id] = nil }
                else { acts[id]?.intervened = "human_input" }
                interrupted = true
            }
            return interrupted
        }
        if interrupted { send(.personInterrupted) }
    }

    private func workspaceAct(pid: pid_t?, bundleURL: URL?, notification: Notification.Name) -> Bool {
        guard let pid else { return false }
        let activation = notification == NSWorkspace.didActivateApplicationNotification
        let termination = notification == NSWorkspace.didTerminateApplicationNotification
        return acts.withLock { acts in
            var restoreAttributed = false
            var isNotTheActs = false, broughtByAct = false
            for (id, act) in acts {
                if termination || (activation && act.intervened == nil), act.pid == pid, let restoration = act.restoration {
                    if act.suppresses { restoreAttributed = true }
                    if restoration == .requested { acts[id] = nil }
                    else { acts[id]?.restoration = nil }
                } else if act.pid == nil, let target = act.bundleURL, target == bundleURL?.standardizedFileURL {
                    acts[id]?.pid = pid
                } else if activation, !act.background, act.expect != .activateOrRaise,
                          let target = act.pid, target != pid {
                    let pressed = MacPersonInput.pressed(since: act.began, settle: 0) != nil
                    if pressed { acts[id]?.intervened = "focus_stolen" }
                    if pressed || !MacPersonInput.hearsPresses { isNotTheActs = true } else { broughtByAct = true }
                }
            }
            return restoreAttributed || !isNotTheActs && (broughtByAct || acts.values.contains { $0.pid == pid && $0.suppresses && (!activation || !$0.background || $0.seated) })
        }
    }

    private struct EfferenceActLease: ~Copyable, Sendable {
        var key: UUID?
        consuming func release(restoring requested: Bool) -> [String: JSONValue] {
            let id = key.take()!
            return MacBodyNerve.shared.acts.withLock { acts in
                if requested, let act = acts[id], act.restoration == .requesting, act.intervened == nil {
                    acts[id]?.restoration = .requested
                    return act.receipt
                }
                return acts.removeValue(forKey: id)?.receipt ?? [:]
            }
        }
        deinit {
            guard let id = key else { return }
            _ = MacBodyNerve.shared.acts.withLock { $0.removeValue(forKey: id) }
        }
    }

    package static func holding<T, Failure: Error>(_ window: MacAXWindowIdentity? = nil, pid: pid_t? = nil, bundleURL: URL? = nil,
                           turn: Turn? = nil, context: MacOperationContext, background: Bool = false,
                           expect: ExpectationKind, isolation: isolated (any Actor)? = #isolation,
                           restorationRequested: ((T) -> Bool)? = nil,
                           observed: ([String: JSONValue]) -> Void = { _ in }, work: () async throws(Failure) -> T) async throws(Failure) -> (value: T, receipt: [String: JSONValue]) {
        let pid = window?.pid ?? pid ?? (bundleURL == nil ? context.seat?.pid : nil)
        guard pid != nil || bundleURL != nil || expect == .hidInput else { return (try await work(), [:]) }
        let key = UUID()
        let act = Act(id: (turn.map { $0.id + ":" } ?? "") + key.uuidString, consequences: turn?[ActConsequences.self],
                      window: window?.nativeWindow,
                      pid: pid, bundleURL: bundleURL?.standardizedFileURL, number: context.seat?.window,
                      background: background || context.seat?.behind == true, seated: context.seat != nil, expect: expect, restoration: restorationRequested == nil ? nil : .requesting)
        let nerve = shared
        nerve.acts.withLock { $0[key] = act }
        return try await withSettledScope(EfferenceActLease(key: key), isolation: isolation,
            work: { (_: borrowing EfferenceActLease) async throws(Failure) -> T in try await work() },
            disposition: { value in value.map { restorationRequested?($0) == true } ?? false },
            release: { (lease: consuming EfferenceActLease, requested: Bool) in lease.release(restoring: requested) }, observed: observed)
    }

    func sheet(on window: AXUIElement, number: Int?, source: JointObserver) {
        guard state.withLock({ $0.worker === source }) else { return }
        recordSheet(on: window, number: number, pid: source.pid)
    }

    func sheetCreated(_ element: AXUIElement) {
        var process: pid_t = 0
        guard unsafe AXUIElementGetPid(element, &process) == .success else { return }
        let pid = process
        recordSheet(on: element, number: nil, pid: pid)
        guard acts.withLock({ $0.values.contains { $0.pid == pid && $0.awaitsSheet && $0.window != nil } }) else { return }
        var parent: CFTypeRef?
        guard AXUIElementSetMessagingTimeout(element, 0.25) == .success else { return }
        defer { _ = AXUIElementSetMessagingTimeout(element, 0) }
        guard unsafe AXUIElementCopyAttributeValue(element, kAXParentAttribute as CFString, &parent) == .success,
              let parent, CFGetTypeID(parent) == AXUIElementGetTypeID() else { return }
        recordSheet(on: parent as! AXUIElement, number: nil, pid: pid)
    }

    private func recordSheet(on window: AXUIElement, number: Int?, pid: pid_t) {
        let parent = MacAXNativeElementIdentity(element: window)
        let matched = acts.withLock { acts in
            var ids: [(String, ActConsequences?)] = []
            for (id, act) in acts where act.pid == pid && act.awaitsSheet {
                if let native = act.window {
                    guard native == parent else { continue }
                } else if let required = act.number {
                    guard number == required else { continue }
                }
                acts[id]?.sheetAppeared = true
                let expected = act.intervened == nil && act.expect == .sheet && (act.window != nil || act.number != nil)
                ids.append((act.id, expected ? act.consequences : nil))
            }
            return ids
        }
        for (id, origin) in matched {
            if let origin { origin.observed(.init("sheet", object: id, version: String(pid))) }
            else { send(.sheet(pid, id)) }
        }
    }
}
