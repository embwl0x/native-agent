import Foundation
import CoreGraphics
import Synchronization
import NativeAgentShared

// Blueprint: | `PersonOnlyWindows.swift` | `PersonOnlyWindows`: which processes are the agent's own windows, two of them while a new one takes over from the one that stood, capture exclusion and input coordination |

public enum PersonOnlyWindows {
    private static let faces = Mutex<Set<Int32>>([])

    public static func isOwnProcess(_ pid: Int32?) -> Bool {
        guard let pid, pid > 0 else { return false }
        return pid == ProcessInfo.processInfo.processIdentifier || isFaceProcess(pid)
    }

    public static func isFaceProcess(_ pid: Int32) -> Bool {
        pid > 0 && faces.withLock { $0.contains(pid) }
    }

    public static func faceStarted(processID: Int32) {
        _ = faces.withLock { $0.insert(processID) }
    }

    public static func faceExited(processID: Int32) {
        _ = faces.withLock { $0.remove(processID) }
    }

    public struct Window: Sendable, Equatable {
        public let number: Int
        public let frame: CGRect

        public init(number: Int, frame: CGRect) {
            self.number = number
            self.frame = frame
        }
    }

    public struct MotorHost: Sendable {
        public let prepare: @Sendable (UUID, CGPoint, Driver?) async throws -> Void
        public let restore: @Sendable (UUID) async throws -> Void
        public let stepAside: @Sendable (Driver?) async throws -> Void
        public let pointer: @Sendable (CGPoint, Bool) -> Void
        public let mark: @Sendable (MarkPresentation?) async throws -> Void
        public let keyboard: (@Sendable () async throws -> Void)?
        public let disconnected: (@Sendable () -> Void)?

        public init(prepare: @escaping @Sendable (UUID, CGPoint, Driver?) async throws -> Void,
                    restore: @escaping @Sendable (UUID) async throws -> Void,
                    stepAside: @escaping @Sendable (Driver?) async throws -> Void,
                    pointer: @escaping @Sendable (CGPoint, Bool) -> Void,
                    mark: @escaping @Sendable (MarkPresentation?) async throws -> Void,
                    keyboard: (@Sendable () async throws -> Void)? = nil,
                    disconnected: (@Sendable () -> Void)? = nil) {
            self.prepare = prepare; self.restore = restore; self.stepAside = stepAside; self.pointer = pointer
            self.mark = mark
            self.keyboard = keyboard
            self.disconnected = disconnected
        }
    }

    private struct State {
        var rendererWindows: [UUID: [Window]] = [:]
        var rendererOverlays: [UUID: Set<Int>] = [:]
        var rendererMotors: [UUID: MotorHost] = [:]
        var lastPersonInputUptime = -Double.infinity
        var motorObserver: (@Sendable () -> Void)?
        var lastMotorSignal = -Double.infinity
    }
    private static let state = Mutex(State())

    public struct Driver: Sendable, Equatable {
        public let session: String
        public let turn: String
        public init(session: String, turn: String) { self.session = session; self.turn = turn }
    }

    public static func stepAsideForScreen(turn: Turn?) async throws {
        let hosts = state.withLock { Array($0.rendererMotors.values) }
        for host in hosts { try await host.stepAside(turn?.windowDriver) }
    }

    public static func installRenderer(connection: UUID, motor: MotorHost) {
        state.withLock { $0.rendererMotors[connection] = motor }
    }

    public static func observeAgent(motor: @escaping @Sendable () -> Void) {
        state.withLock { $0.motorObserver = motor }
    }

    public static func noteAgentMotor() {
        let uptime = ProcessInfo.processInfo.systemUptime
        let observer = state.withLock { state -> (@Sendable () -> Void)? in
            guard uptime - state.lastMotorSignal >= 0.5, let observer = state.motorObserver else { return nil }
            state.lastMotorSignal = uptime
            return observer
        }
        observer?()
    }

    public static func noteAgentPointer(at point: CGPoint, pressed: Bool) {
        let hosts = state.withLock { Array($0.rendererMotors.values) }
        for host in hosts { host.pointer(point, pressed) }
    }

    public static func noteAgentMark(_ mark: MarkPresentation?) async throws -> Int {
        let hosts = state.withLock { Array($0.rendererMotors.values) }
        var shown = 0
        for host in hosts {
            do {
                try await host.mark(mark)
                shown += 1
            } catch let absent as WireFailure where absent.code == OwnControlName.absentCode {}
        }
        return shown
    }

    public static func updateRenderer(connection: UUID, windows: [Window]) {
        state.withLock { $0.rendererWindows[connection] = windows }
    }

    public static func setRendererOverlays(connection: UUID, numbers: Set<Int>) {
        state.withLock { $0.rendererOverlays[connection] = numbers }
    }

    public static func removeRenderer(connection: UUID) {
        let motor = state.withLock {
            $0.rendererWindows.removeValue(forKey: connection)
            $0.rendererOverlays.removeValue(forKey: connection)
            let motor = $0.rendererMotors.removeValue(forKey: connection)
            return motor
        }
        motor?.disconnected?()
    }

    public static var isShowing: Bool {
        state.withLock { $0.rendererWindows.values.contains { !$0.isEmpty } }
    }

    public static func contains(number: Int) -> Bool {
        state.withLock {
            $0.rendererWindows.values.joined().contains { $0.number == number } || $0.rendererOverlays.values.contains { $0.contains(number) }
        }
    }

    public static func isOverlay(number: Int) -> Bool {
        state.withLock { $0.rendererOverlays.values.contains { $0.contains(number) } }
    }

    public static func contains(point: CGPoint) -> Bool {
        state.withLock { $0.rendererWindows.values.joined().contains { $0.frame.contains(point) } }
    }

    public static func withAgentPointer(at point: CGPoint, driver: Driver? = nil, emit: (Set<UUID>) async throws -> Void) async throws {
        let (hosts, connections) = state.withLock { state in
            (Array(state.rendererMotors.values), Set(state.rendererMotors.keys))
        }
        let operation = UUID()
        var attempted: [MotorHost] = []
        var failure: (any Error)?
        do {
            for host in hosts {
                attempted.append(host)
                try await settle { try await host.prepare(operation, point, driver) }
            }
            try Task.checkCancellation()
            try await emit(connections)
        } catch { failure = error }
        let held = attempted
        let releaseFailures = await settle {
            var failures: [String] = []
            for host in held {
                do { try await host.restore(operation) }
                catch { failures.append(error.localizedDescription) }
            }
            return failures
        }
        if !releaseFailures.isEmpty {
            throw MotorFailure(detail: ([failure?.localizedDescription].compactMap { $0 } + releaseFailures).joined(separator: "\n"))
        }
        if let failure { throw failure }
    }

    public struct MotorFailure: Error, LocalizedError, Sendable {
        public let detail: String
        public var errorDescription: String? { detail }
        public init(detail: String) { self.detail = detail }
    }

    public static let keyboardRefusal = """
        A NativeAgent window has the keyboard, so nothing was typed: a key now would land in the user's text. Bring the target app forward, then \
        continue.
        """

    public static func requireKeyboardFree() async throws {
        let renderers = state.withLock { Array($0.rendererMotors.values) }
        for host in renderers { try await host.keyboard?() }
    }

    public static func notePersonInput() {
        let uptime = ProcessInfo.processInfo.systemUptime
        state.withLock { $0.lastPersonInputUptime = uptime }
    }

    public static func secondsSincePersonInput() -> TimeInterval {
        let uptime = ProcessInfo.processInfo.systemUptime
        let last = state.withLock { $0.lastPersonInputUptime }
        return last.isFinite ? uptime - last : .infinity
    }
}
