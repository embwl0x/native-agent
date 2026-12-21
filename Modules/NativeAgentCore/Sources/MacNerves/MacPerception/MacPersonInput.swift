import CoreFoundation
import Foundation
import Synchronization
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import CoreGraphics
import Darwin
// Blueprint: | `MacPersonInput.swift` | `MacPersonInput`, `observeReturn`, `pressed(since:)`, `NativeAgentMacEventIdentity`, `ScriptedInputSources` |

public enum NativeAgentMacEventIdentity {
    public static let sourceUserData: Int64 = 0x4E_41_54_49_56_45
}

public enum ScriptedInputSources {
    private static let running = Mutex(0)

    public static func during<T>(_ body: () async throws -> T) async rethrows -> T {
        running.withLock { $0 += 1 }
        defer { running.withLock { $0 -= 1 } }
        return try await body()
    }

    static var isRunning: Bool { running.withLock { $0 > 0 } }

}

public enum MacPersonInput {
    public static let activeWindow: TimeInterval = 3

    static let ownEventTolerance: TimeInterval = 0.1

    private static let lastPostedHIDUptime = Mutex(-Double.infinity)

    static func notePostedHIDEvent() {
        noteAgentPost(targeted: false)
        lastPostedHIDUptime.withLock { $0 = ProcessInfo.processInfo.systemUptime }
        PersonOnlyWindows.noteAgentMotor()
    }

    private static func secondsSinceLastPostedHIDEvent() -> TimeInterval {
        lastPostedHIDUptime.withLock { ProcessInfo.processInfo.systemUptime - $0 }
    }

    public static func activeSecondsAgo() -> Double? {
        guard !PersonOnlyWindows.isShowing else { return nil }
        if let seconds = idle()?.seconds {
            guard seconds < activeWindow, PersonOnlyWindows.secondsSincePersonInput() > seconds + ownEventTolerance
            else { return nil }
            return seconds
        }
        let idle = CGEventSource.secondsSinceLastEventType(
            .combinedSessionState, eventType: CGEventType(rawValue: ~0) ?? .null
        )
        guard idle.isFinite, idle >= 0, idle < activeWindow,
              abs(idle - secondsSinceLastPostedHIDEvent()) > ownEventTolerance,
              abs(idle - PersonOnlyWindows.secondsSincePersonInput()) > ownEventTolerance
        else { return nil }
        return idle
    }

    private struct State {
        var lastPerson = -Double.infinity
        var lastPress = -Double.infinity
        var lastPressKeyboard = false
        var lastSynthetic = -Double.infinity
        var lastBlind = -Double.infinity
        var started = Double.infinity
        var quietFrom = Double.infinity
        var port: HeldHandle<CFMachPort>?
        var away = false
        var presenceTransition: (here: Bool, since: Date)?
        var returnAfter: Date?
        var awayDue: HeldHandle<CFRunLoopTimer>?
        var inputRunLoop: HeldHandle<CFRunLoop>?
        var inputSource: HeldHandle<CFRunLoopSource>?
        var inputThread: HeldHandle<Thread>?
        var settleAgain = false
    }
    private static let clock = Mutex(State())

    public struct PresenceChanged: NotificationCenter.AsyncMessage {
        public typealias Subject = NSObject
        public let here: Bool
        public let idleSeconds: Double
    }

    private static let launchListening: Bool = listen()
    public static var listening: Bool {
        _ = launchListening
        return clock.withLock { $0.port != nil }
    }

    public static func startPresenceWakes() {
        guard listening else { return }
        settleSoon()
    }

    private static func listen() -> Bool {
        guard CGPreflightListenEventAccess() else { return false }
        let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged,
                                    .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
                                    .otherMouseDown, .otherMouseUp, .mouseMoved,
                                    .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel]
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
            eventsOfInterest: types.reduce(CGEventMask(1) << 14) { $0 | CGEventMask(1) << $1.rawValue },
            callback: { _, type, event, _ in
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    MacPersonInput.clock.withLock { state in
                        state.port.map { CGEvent.tapEnable(tap: $0.value, enable: true) }
                    }
                } else {
                    if MacPersonInput.note(event),
                       MacPersonInput.clock.withLock({ $0.away || $0.returnAfter != nil }) {
                        MacPersonInput.settle()
                    }
                }
                return unsafe Unmanaged.passUnretained(event)
            }, userInfo: nil
        ), let made = CFMachPortCreateRunLoopSource(nil, tap, 0) else { return false }
        nonisolated(unsafe) let source = made
        nonisolated(unsafe) let due = CFRunLoopTimerCreateWithHandler(nil, Double.greatestFiniteMagnitude, awayAfter, 0, 0) { _ in
            MacPersonInput.settle()
        }
        nonisolated(unsafe) let ownedTap = tap
        let thread = Thread {
            defer {
                unsafe CFRunLoopSourceInvalidate(source)
                unsafe CFRunLoopTimerInvalidate(due)
                unsafe CFMachPortInvalidate(ownedTap)
                clock.withLock { state in
                    state.port = nil; state.awayDue = nil; state.inputSource = nil; state.inputRunLoop = nil; state.inputThread = nil
                }
            }
            clock.withLock { state in
                let loop = CFRunLoopGetCurrent()
                state.inputRunLoop = HeldHandle(loop!)
                unsafe CFRunLoopAddSource(loop, source, .commonModes)
                unsafe CFRunLoopAddTimer(loop, due, .commonModes)
            }
            CFRunLoopRun()
        }
        thread.name = "com.nativeagent.person-input"
        let kept = remembered(), now = Date(), quiet = idleAtLeast() ?? 0
        let admitted = clock.withLock { state in
            state.awayDue = unsafe HeldHandle(due!)
            state.port = unsafe HeldHandle(ownedTap)
            state.inputSource = unsafe HeldHandle(source)
            state.started = ProcessInfo.processInfo.systemUptime
            state.quietFrom = state.started - quiet
            if let kept, now.addingTimeInterval(-quiet) <= kept.at {
                state.quietFrom = min(state.quietFrom, state.started - now.timeIntervalSince(kept.person))
            }
            state.inputThread = HeldHandle(thread)
            thread.start()
            return true
        }
        return admitted
    }

    private static func note(_ event: CGEvent) -> Bool {
        let person = NativePersonInput.isPerson(event)
        let uptime = TimeInterval(event.timestamp) / 1_000_000_000
        let keyboard = event.type == .keyDown
        let press = event.getIntegerValueField(.eventSourceUserData) != NativeAgentMacEventIdentity.sourceUserData
            && (keyboard || [CGEventType.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type)
                && !PersonOnlyWindows.contains(point: event.location))
        clock.withLock { state in
            if person { state.lastPerson = max(state.lastPerson, uptime) }
            else { state.lastSynthetic = max(state.lastSynthetic, uptime) }
            if press, uptime > state.lastPress { state.lastPress = uptime; state.lastPressKeyboard = keyboard }
        }
        if person { MacBodyNerve.shared.notePersonInput() }
        return person
    }

    private static func settle() {
        clock.withLock { $0.settleAgain = false }
        let fact = presence()
        if let fact {
            let since = Date().addingTimeInterval((fact.here ? 0 : awayAfter) - fact.seconds)
            let changed = clock.withLock { state in
                let returned = fact.here && (state.returnAfter.map { since > $0 } ?? false)
                guard fact.here == state.away || returned else { return false }
                state.away = !fact.here
                if returned || !fact.here { state.returnAfter = nil }
                state.presenceTransition = (fact.here, since)
                return true
            }
            if changed {
                NotificationCenter.default.post(PresenceChanged(here: fact.here, idleSeconds: fact.seconds.rounded()))
            }
        }
        let wait = clock.withLock { $0.away } ? 315_360_000 : awayAfter - min(fact?.seconds ?? idleAtLeast() ?? 0, awayAfter)
        clock.withLock { state in
            state.awayDue.map { CFRunLoopTimerSetNextFireDate($0.value, CFAbsoluteTimeGetCurrent() + (state.settleAgain ? 0 : wait)) }
        }
    }

    private static func markUnseen(now: Double, state: inout State) -> Bool {
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0) ?? .null)
        let input = now - idle
        guard idle.isFinite, input > max(state.lastPerson, state.lastSynthetic) + ownEventTolerance else { return false }
        let ownInput = ScriptedInputSources.isRunning
            || abs(idle - secondsSinceLastPostedHIDEvent()) <= ownEventTolerance
        if input > state.started, !ownInput { state.lastPerson = input; return true }
        state.lastBlind = now
        return false
    }

    private static func settleSoon() {
        clock.withLock { state in
            state.settleAgain = true
            state.awayDue.map { CFRunLoopTimerSetNextFireDate($0.value, CFAbsoluteTimeGetCurrent()) }
        }
    }

    static func noteAgentPost(targeted: Bool) {
        guard listening else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let seen = clock.withLock { state in
            let seen = markUnseen(now: now, state: &state)
            if targeted { state.lastSynthetic = now }
            return seen
        }
        if seen { settleSoon() }
    }

    public static func idle() -> (seconds: Double?, lastInput: String)? {
        guard listening, CGPreflightListenEventAccess() else { return nil }
        let now = ProcessInfo.processInfo.systemUptime
        let (seen, idle): (Bool, (seconds: Double?, lastInput: String)) = clock.withLock { state in
            let seen = markUnseen(now: now, state: &state)
            let newest = max(state.lastPerson, state.lastSynthetic)
            return (seen, (state.lastPerson > state.lastBlind ? now - state.lastPerson : nil,
                           newest <= state.lastBlind ? "unknown" : state.lastSynthetic > state.lastPerson ? "agent" : "person"))
        }
        if seen { settleSoon() }
        return idle
    }

    public static func idleAtLeast() -> Double? {
        let any = CGEventSource.secondsSinceLastEventType(
            .combinedSessionState, eventType: CGEventType(rawValue: ~0) ?? .null
        )
        return any.isFinite && any >= 0 ? any : nil
    }

    static func hasRecentPersonInput(after boundary: TimeInterval, within threshold: TimeInterval) -> Bool {
        guard !MacBodyNerve.shared.hasActiveForegroundScope else { return false }
        let now = ProcessInfo.processInfo.systemUptime
        let age: TimeInterval
        if let monitored = idle() {
            guard let seconds = monitored.seconds else { return false }
            age = seconds
        } else {
            age = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: ~0) ?? .null)
            guard age + ownEventTolerance < secondsSinceLastPostedHIDEvent() else { return false }
        }
        return age >= 0 && age <= threshold && now - age > boundary
    }

    private struct Remembered: Codable {
        let person: Date
        let at: Date
    }

    private static var rememberedURL: URL {
        defaultDataRoot().appendingPathComponent("body/person_input.json")
    }

    private static func remembered() -> Remembered? {
        (try? Data(contentsOf: rememberedURL)).flatMap { try? JSONDecoder().decode(Remembered.self, from: $0) }
    }

    public static func remember() throws {
        guard listening else { return }
        let now = Date(), uptime = ProcessInfo.processInfo.systemUptime
        let person: Double? = clock.withLock { state in
            state.lastPerson.isFinite ? state.lastPerson : state.quietFrom.isFinite ? state.quietFrom : nil
        }
        guard let person else { return }
        let data = try JSONEncoder().encode(Remembered(person: now.addingTimeInterval(person - uptime), at: now))
        try FileManager.default.createDirectory(at: rememberedURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: rememberedURL, options: .atomic)
    }

    public static let awayAfter: TimeInterval = 300
    static let pressSettle: TimeInterval = 0.5

    static func pressed(since began: TimeInterval) -> String? {
        guard listening else { return nil }
        return clock.withLock { $0.lastPress > began - pressSettle ? ($0.lastPressKeyboard ? "keyboard" : "pointer") : nil }
    }

    public static func observeReturn(after departure: Date) {
        guard listening else { return }
        let armed = clock.withLock { state in
            if let settled = state.presenceTransition,
               !settled.here || settled.since >= departure { return false }
            if let pending = state.returnAfter, pending <= departure { return false }
            state.returnAfter = departure
            return true
        }
        if armed { settleSoon() }
    }

    public static func presence() -> (here: Bool, seconds: Double)? {
        let heard = idle()
        let unseen = heard == nil ? nil : clock.withLock { state in
            state.lastPerson == -.infinity && state.quietFrom.isFinite ? ProcessInfo.processInfo.systemUptime - state.quietFrom : nil
        }
        let seconds = heard?.seconds ?? [unseen, idleAtLeast()].compactMap { $0 }.max().flatMap { $0 >= awayAfter ? $0 : nil }
        return seconds.map { ($0 < awayAfter, $0) }
    }

    public static func presenceChange() -> (here: Bool, since: Date)? {
        guard let fact = presence() else { return nil }
        return clock.withLock { state in
            guard let transition = state.presenceTransition, transition.here == fact.here else { return nil }
            return transition
        }
    }

    public static var presenceDetail: JSONValue {
        guard let fact = presence() else {
            return .object(["here": .null, "idle_seconds": .null,
                            "unknown": .string(idle() == nil ? "input_monitoring_needed" : "not_seen_since_launch")])
        }
        return .object(["here": .bool(fact.here), "idle_seconds": .int(Int64(fact.seconds.rounded()))])
    }

    public static var idleDetail: [String: JSONValue] {
        guard let idle = idle() else {
            return ["permission": .string("input_monitoring_needed"), "last_input": .string("unknown")]
        }
        var detail: [String: JSONValue] = ["last_input": .string(idle.lastInput)]
        if let seconds = idle.seconds { detail["person_idle_seconds"] = .double((seconds * 10).rounded() / 10) }
        return detail
    }
}
