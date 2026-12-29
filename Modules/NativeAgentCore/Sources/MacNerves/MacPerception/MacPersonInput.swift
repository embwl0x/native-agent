import CoreFoundation
import Foundation
import Synchronization
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import CoreGraphics
import Darwin
// Blueprint: | `MacPersonInput.swift` | `MacPersonInput`: when the user last touched this Mac, from the Mac's own clock and count of hardware input less what the agent posted on the screen, and presence from it; the input tap only hears a press that stops the hands; `observeReturn`, `observeTouch`, `pressed(since:)`, `NativeAgentMacEventIdentity`, `ScriptedInputSources` |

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
    public static let awayAfter: TimeInterval = 300
    static let pressSettle: TimeInterval = 0.5
    private static let returnPoll: TimeInterval = 5
    private static let ownEventTolerance: TimeInterval = 0.1
    private static let postLands: TimeInterval = 1

    private static let anyInput = CGEventType(rawValue: ~0) ?? .null
    private static var inputCount: UInt32 { CGEventSource.counterForEventType(.hidSystemState, eventType: anyInput) }

    static func sinceAnyInput() -> TimeInterval {
        max(0, CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: anyInput))
    }

    private struct State {
        var lastPerson = lastBeforeLaunch
        var others = inputCount
        var posted: UInt32 = 0
        var lastPost = -Double.infinity
        var away = false
        var presenceTransition: (here: Bool, since: Date)?
        var returnAfter: Date?
        var touchAfter: Date?
        var lastPress = -Double.infinity
        var lastPressKeyboard = false
        var port: HeldHandle<CFMachPort>?
        var inputRunLoop: HeldHandle<CFRunLoop>?
        var inputSource: HeldHandle<CFRunLoopSource>?
        var inputThread: HeldHandle<Thread>?

        mutating func look() -> (idle: TimeInterval, own: Bool) {
            let idle = sinceAnyInput(), sincePost = ProcessInfo.processInfo.systemUptime - lastPost
            let own = ScriptedInputSources.isRunning || abs(idle - sincePost) <= ownEventTolerance
            let heard = inputCount &- posted
            let grown = Int32(bitPattern: heard &- others)
            if grown > 0, !own { lastPerson = max(lastPerson, Date().addingTimeInterval(-idle)) }
            if grown > 0 || sincePost > postLands { others = heard }
            return (idle, own)
        }
    }
    private static let clock = Mutex(State())

    static func notePosted(addressed: Bool) {
        clock.withLock { state in
            _ = state.look()
            if !addressed { state.posted &+= 1 }
            state.lastPost = ProcessInfo.processInfo.systemUptime
        }
        PersonOnlyWindows.noteAgentMotor()
    }

    public static var lastInput: Date { clock.withLock { _ = $0.look(); return $0.lastPerson } }

    public static func presence() -> (here: Bool, seconds: Double) {
        let seconds = max(0, Date().timeIntervalSince(lastInput))
        return (seconds < awayAfter, seconds)
    }

    public static func activeSecondsAgo() -> Double? {
        let seconds = presence().seconds
        guard !PersonOnlyWindows.isShowing, seconds < activeWindow,
              PersonOnlyWindows.secondsSincePersonInput() > seconds + ownEventTolerance else { return nil }
        return seconds
    }

    static func hasRecentPersonInput(after boundary: TimeInterval, within threshold: TimeInterval) -> Bool {
        guard !MacBodyNerve.shared.hasActiveForegroundScope else { return false }
        let age = presence().seconds
        return age <= threshold && ProcessInfo.processInfo.systemUptime - age > boundary
    }

    public struct PresenceChanged: NotificationCenter.AsyncMessage {
        public typealias Subject = NSObject
        public let here: Bool
        public let idleSeconds: Double
    }

    public struct Touched: NotificationCenter.AsyncMessage {
        public typealias Subject = NSObject
    }

    private static let following = Mutex<Task<Void, Never>?>(nil)

    public static func start() {
        _ = listening
        following.withLock { if $0 == nil { $0 = follow() } }
    }

    private static func follow() -> Task<Void, Never> {
        Task.detached(priority: .utility) {
            while !Task.isCancelled {
                let wait = settle()
                try? await Task.sleep(for: .seconds(wait), tolerance: .seconds(wait / 10))
            }
        }
    }

    private static func settle() -> TimeInterval {
        let fact = presence()
        let since = Date().addingTimeInterval((fact.here ? 0 : awayAfter) - fact.seconds)
        let (changed, touched, watching) = clock.withLock { state -> (Bool, Bool, Bool) in
            let returned = fact.here && (state.returnAfter.map { since > $0 } ?? false)
            let changed = fact.here == state.away || returned
            if changed {
                state.away = !fact.here
                state.returnAfter = nil
                state.presenceTransition = (fact.here, since)
            }
            let touched = state.touchAfter.map { state.lastPerson > $0 } ?? false
            if touched { state.touchAfter = nil }
            return (changed, touched, state.away || state.returnAfter != nil || state.touchAfter != nil)
        }
        if changed {
            NotificationCenter.default.post(PresenceChanged(here: fact.here, idleSeconds: fact.seconds.rounded()))
        }
        if touched { NotificationCenter.default.post(Touched()) }
        return watching ? returnPoll : max(1, awayAfter - fact.seconds)
    }

    public static func observeReturn(after departure: Date) {
        let armed = clock.withLock { state in
            if let settled = state.presenceTransition, !settled.here || settled.since >= departure { return false }
            if let pending = state.returnAfter, pending <= departure { return false }
            state.returnAfter = departure
            return true
        }
        if armed { followNow() }
    }

    public static func observeTouch(after sight: Date) {
        let armed = clock.withLock { state in
            defer { state.touchAfter = max(state.touchAfter ?? sight, sight) }
            return state.touchAfter == nil
        }
        if armed { followNow() }
    }

    private static func followNow() {
        following.withLock { task in
            guard let running = task else { return }
            running.cancel()
            task = follow()
        }
    }

    public static func presenceChange() -> (here: Bool, since: Date)? {
        let here = presence().here
        return clock.withLock { state in
            guard let transition = state.presenceTransition, transition.here == here else { return nil }
            return transition
        }
    }

    static var personNow: SystemInfo.Person {
        let fact = presence()
        return .init(here: fact.here, idleSeconds: Int(fact.seconds.rounded()))
    }

    public static var idleDetail: [String: JSONValue] {
        let own = clock.withLock { $0.look().own }
        return ["last_input": .string(own ? "agent" : "person"), "person_idle_seconds": .double((presence().seconds * 10).rounded() / 10)]
    }

    private struct Remembered: Codable, Sendable, Equatable {
        let person: Date
        let at: Date
    }

    private static var remembered: Kept<Remembered?> {
        .at(defaultDataRoot().appendingPathComponent("body/person_input.json"), empty: nil, form: .json())
    }

    private static let lastBeforeLaunch: Date = {
        let input = Date().addingTimeInterval(-sinceAnyInput())
        guard let kept = try? remembered.read(.startOver), input <= kept.at else { return input }
        return kept.person
    }()

    public static func remember() throws {
        let now = Remembered(person: lastInput, at: Date())
        try remembered.edit(.startOver) { $0 = now }
    }

    private static let launchListening: Bool = listen()
    private static var listening: Bool {
        _ = launchListening
        return clock.withLock { $0.port != nil }
    }

    static var hearsPresses: Bool { listening }

    private static func listen() -> Bool {
        guard CGPreflightListenEventAccess() else { return false }
        let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged,
                                    .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
                                    .otherMouseDown, .otherMouseUp, .mouseMoved,
                                    .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel]
        guard let tap = unsafe CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
            eventsOfInterest: types.reduce(CGEventMask(1) << 14) { $0 | CGEventMask(1) << $1.rawValue },
            callback: { _, type, event, _ in
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    MacPersonInput.clock.withLock { state in
                        state.port.map { CGEvent.tapEnable(tap: $0.value, enable: true) }
                    }
                } else { MacPersonInput.note(event) }
                return unsafe Unmanaged.passUnretained(event)
            }, userInfo: nil
        ), let made = CFMachPortCreateRunLoopSource(nil, tap, 0) else { return false }
        nonisolated(unsafe) let source = made
        nonisolated(unsafe) let ownedTap = tap
        let thread = Thread {
            defer {
                unsafe CFRunLoopSourceInvalidate(source)
                unsafe CFMachPortInvalidate(ownedTap)
                clock.withLock { state in
                    state.port = nil; state.inputSource = nil; state.inputRunLoop = nil; state.inputThread = nil
                }
            }
            clock.withLock { state in
                let loop = CFRunLoopGetCurrent()
                state.inputRunLoop = HeldHandle(loop!)
                unsafe CFRunLoopAddSource(loop, source, .commonModes)
            }
            CFRunLoopRun()
        }
        thread.name = "com.nativeagent.person-input"
        clock.withLock { state in
            state.port = unsafe HeldHandle(ownedTap)
            state.inputSource = unsafe HeldHandle(source)
            state.inputThread = HeldHandle(thread)
            thread.start()
        }
        return true
    }

    private static func note(_ event: CGEvent) {
        let uptime = TimeInterval(event.timestamp) / 1_000_000_000
        let keyboard = event.type == .keyDown
        let press = event.getIntegerValueField(.eventSourceUserData) != NativeAgentMacEventIdentity.sourceUserData
            && (keyboard || [CGEventType.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type)
                && !PersonOnlyWindows.contains(point: event.location))
        if press {
            clock.withLock { state in
                if uptime > state.lastPress { state.lastPress = uptime; state.lastPressKeyboard = keyboard }
            }
        }
        if NativePersonInput.isPerson(event) { MacBodyNerve.shared.notePersonInput() }
    }

    static func pressed(since began: TimeInterval, settle: TimeInterval = pressSettle) -> String? {
        guard listening else { return nil }
        return clock.withLock { $0.lastPress > began - settle ? ($0.lastPressKeyboard ? "keyboard" : "pointer") : nil }
    }
}
