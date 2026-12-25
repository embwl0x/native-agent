import Synchronization
// Blueprint: | `ChatContentCache.swift` | Process-local bounded FIFO storage for parsed chat |

public final class ChatContentCache<Value: Sendable>: Sendable {
    private struct State {
        var cache: [String: Value] = [:]
        var order: [String] = []
        var totalChars = 0
    }
    private let state = Mutex(State())
    private let capacity = 300
    private let charBudget = 4_000_000

    public init() {}

    func rest() { state.withLock { $0 = State() } }

    public func lookup(_ content: String) -> Value? {
        return state.withLock { $0.cache[content] }
    }

    public func insertIfAbsent(_ parsed: Value, for content: String) {
        guard !MemoryPressureSense.isShort else { return }
        state.withLock { state in
            if state.cache[content] == nil {
                state.cache[content] = parsed
                state.order.append(content)
                state.totalChars += content.count
                while state.order.count > capacity || (state.totalChars > charBudget && state.order.count > 1) {
                    let evicted = state.order.removeFirst()
                    state.totalChars -= evicted.count
                    state.cache.removeValue(forKey: evicted)
                }
            }
        }
    }
}
