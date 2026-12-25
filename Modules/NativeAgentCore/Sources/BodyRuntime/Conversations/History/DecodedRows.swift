import NativeAgentCore
import PersistenceCore
import Synchronization
// Blueprint: | `DecodedRows.swift` | `DecodedRows`: the saved rows that are open now, one bounded store for every conversation, weighed by what they take in memory. The rows used longest ago leave first; a row that left is read from its file when it is asked for again |

enum DecodedRows {
    private struct Open {
        let row: JSONValue
        let weight: Int
        var used: UInt64
    }

    private struct State {
        var open: [UInt64: Open] = [:]
        var weight = 0
        var count: UInt64 = 0
    }

    private static let maximumWeight = 32 * 1024 * 1024
    private static let state = Mutex(State())

    static func row(_ mark: UInt64) -> JSONValue? {
        state.withLock { state in
            state.count += 1
            state.open[mark]?.used = state.count
            return state.open[mark]?.row
        }
    }

    static func rest() -> Int {
        let released = state.withLock { state in
            defer { (state.open, state.weight) = ([:], 0) }
            return (state.open, state.weight)
        }
        return released.1
    }

    static func keep(_ row: JSONValue, as mark: UInt64) {
        let weight = row.heldBytes
        guard weight <= maximumWeight else { return }
        let released = state.withLock { state -> [Open] in
            state.count += 1
            var released = [state.open.updateValue(Open(row: row, weight: weight, used: state.count), forKey: mark)].compactMap { $0 }
            state.weight += weight - released.reduce(0) { $0 + $1.weight }
            guard state.weight > maximumWeight else { return released }
            for (mark, open) in state.open.sorted(by: { $0.value.used < $1.value.used }) where state.weight > maximumWeight / 4 * 3 {
                state.weight -= open.weight
                state.open[mark] = nil
                released.append(open)
            }
            return released
        }
        withExtendedLifetime(released) {}
    }
}

extension String {
    var heldBytes: Int { utf8.count > 15 ? utf8.count + 32 : 0 }
}

extension JSONValue {
    var heldBytes: Int {
        switch self {
        case .null, .bool, .int, .double: 0
        case .string(let text): text.heldBytes
        case .array(let values): values.reduce(32) { $0 + MemoryLayout<JSONValue>.stride + $1.heldBytes }
        case .object(let fields):
            fields.reduce(48 + fields.capacity * 4 / 3 * (MemoryLayout<String>.stride + MemoryLayout<JSONValue>.stride)) {
                $0 + $1.key.heldBytes + $1.value.heldBytes
            }
        }
    }
}
