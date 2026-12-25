import Foundation
import Network
import Synchronization

// Blueprint: | `NetworkSense.swift` | One path monitor; network-return waits that say when the path is missing, body wakes and attention follow dated path edges, and a sleeping Mac reaches nothing until it wakes |

public enum NetworkSense {
    private static let owner = Owner()
    public struct Changed: NotificationCenter.AsyncMessage {
        public typealias Subject = NSObject
        public let isUp: Bool
        public let at: Date
    }

    public static var isUp: Bool { owner.isUp }
    package static var reachable: Bool { owner.reachable }
    public static var changes: AsyncStream<Bool> { owner.changes() }
    public static func sleeps() { owner.rest(true) }
    public static func wakes() { owner.rest(false) }

    public static func returns(missing: @Sendable () async throws -> Void) async throws {
        try Task.checkCancellation()
        for await up in changes {
            try Task.checkCancellation()
            if up { return }
            try await missing()
        }
        throw CancellationError()
    }

    private final class Owner: Sendable {
        private let monitor = NWPathMonitor()
        private let queue = DispatchQueue(label: "NativeAgent.network")
        private struct State: Sendable {
            var up: Bool?
            var isAsleep = false
            var observers: [UUID: AsyncStream<Bool>.Continuation] = [:]

            var reaches: Bool? { up.map { $0 && !isAsleep } }

            mutating func move(_ change: (inout State) -> Void) {
                let before = reaches
                change(&self)
                guard let reaches, reaches != before else { return }
                for observer in observers.values { observer.yield(reaches) }
            }
        }
        private let state = Mutex(State())

        init() {
            monitor.pathUpdateHandler = { [weak self] path in
                self?.receive(path.status == .satisfied)
            }
            monitor.start(queue: queue)
        }

        var isUp: Bool { state.withLock { $0.up == true } }

        var reachable: Bool { state.withLock { $0.reaches == true } }

        func changes() -> AsyncStream<Bool> {
            let pair = AsyncStream<Bool>.makeStream()
            let id = UUID()
            state.withLock {
                $0.observers[id] = pair.continuation
                if let reaches = $0.reaches { pair.continuation.yield(reaches) }
            }
            pair.continuation.onTermination = { [weak self] _ in
                self?.state.withLock { _ = $0.observers.removeValue(forKey: id) }
            }
            return pair.stream
        }

        func rest(_ asleep: Bool) { state.withLock { $0.move { $0.isAsleep = asleep } } }

        private func receive(_ value: Bool) {
            let edge = state.withLock { state -> (changed: Bool, first: Bool) in
                guard state.up != value else { return (false, false) }
                let first = state.up == nil
                state.move { $0.up = value }
                return (true, first)
            }
            guard edge.changed else { return }
            if !edge.first {
                NotificationCenter.default.post(Changed(isUp: value, at: Date()))
            }
        }
    }
}
