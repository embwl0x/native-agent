import Dispatch
import Foundation
import Synchronization

// Blueprint: | `MemoryPressureSense.swift` | The one memory-pressure source a process has: its level now, and each level as it comes, for whatever holds memory it can give back |

public enum MemoryPressureSense {
    public enum Level: Sendable, Equatable { case normal, warning, critical }
    private static let owner = Owner()

    public static var current: Level? { owner.current }
    public static var isShort: Bool { (current ?? .normal) != .normal }
    public static var changes: AsyncStream<Level> { owner.changes() }

    private final class Owner: Sendable {
        private struct State: Sendable {
            var level: Level?
            var observers: [UUID: AsyncStream<Level>.Continuation] = [:]
        }
        private let state = Mutex(State())

        init() {
            let source = DispatchSource.makeMemoryPressureSource(
                eventMask: [.normal, .warning, .critical],
                queue: DispatchQueue(label: "NativeAgent.memoryPressure", qos: .utility)
            )
            source.setEventHandler { @Sendable [weak self] in
                let flags = source.data
                self?.receive(flags.contains(.critical) ? .critical : flags.contains(.warning) ? .warning : .normal)
            }
            source.resume()
        }

        var current: Level? { state.withLock { $0.level } }

        func changes() -> AsyncStream<Level> {
            let pair = AsyncStream<Level>.makeStream()
            let id = UUID()
            state.withLock {
                $0.observers[id] = pair.continuation
                if let level = $0.level { pair.continuation.yield(level) }
            }
            pair.continuation.onTermination = { [weak self] _ in
                self?.state.withLock { _ = $0.observers.removeValue(forKey: id) }
            }
            return pair.stream
        }

        private func receive(_ level: Level) {
            state.withLock { state in
                guard state.level != level else { return }
                state.level = level
                for observer in state.observers.values { observer.yield(level) }
            }
        }
    }
}
