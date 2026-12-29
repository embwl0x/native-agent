import CryptoKit
import Synchronization
// Blueprint: | `TextMemo.swift` | `TextMemo`: a UTF-8 digest remembers a verdict or a changed string. Unchanged text comes from the caller. Two halves count the dictionary space and the strings they keep, promoting hits out of the older half |

public final class TextMemo<Value: Sendable>: Sendable {
    private typealias Key = SHA256.Digest

    private struct State: Sendable {
        var current: [Key: Value] = [:]
        var past: [Key: Value] = [:]
        var payload = 0

        var tableBytesAfterInsert: Int {
            let capacity = current.capacity
            let slots = max(4, (capacity + 1) * 4 / 3) * (current.count == capacity ? 2 : 1)
            return 64 + slots * (MemoryLayout<Key>.stride + MemoryLayout<Value>.stride + 1)
        }
    }

    private let state = Mutex(State())
    private let half: Int
    private let size: @Sendable (Value) -> Int

    public init(byteBound: Int, size: @escaping @Sendable (Value) -> Int) {
        half = byteBound / 2
        self.size = size
    }

    public func value(for text: String, compute: (String) -> Value) -> Value {
        var input = text
        let key = input.withUTF8 { bytes in
            var hash = SHA256()
            unsafe hash.update(bufferPointer: UnsafeRawBufferPointer(bytes))
            return hash.finalize()
        }
        let (known, current) = state.withLock { state -> (Value?, Bool) in
            if let hit = state.current[key] { return (hit, true) }
            return (state.past[key], false)
        }
        if let known, current { return known }
        let result = known ?? compute(text)
        let cost = size(result)
        guard cost <= half / 4 else { return result }
        state.withLock { state in
            guard state.current[key] == nil else { return }
            if state.tableBytesAfterInsert + state.payload + cost > half {
                state.past = state.current
                state.current = [:]
                state.payload = 0
            }
            state.past.removeValue(forKey: key)
            state.current.updateValue(result, forKey: key)
            state.payload += cost
        }
        return result
    }
}

extension TextMemo where Value == String? {
    public convenience init(byteBound: Int) {
        self.init(byteBound: byteBound) { value in
            guard let value, value.utf8.count > 15 else { return 0 }
            return value.utf8.count + 32
        }
    }

    public func redacted(_ text: String, compute: (String) -> String) -> String {
        value(for: text) { input in
            let output = compute(input)
            return output.utf8.elementsEqual(input.utf8) ? nil : output
        } ?? text
    }
}
