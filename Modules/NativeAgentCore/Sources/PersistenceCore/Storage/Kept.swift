import Foundation
import NativeAgentShared
import Synchronization
// Blueprint: | `Kept.swift` | `Kept<Value>`: one saved value at a path, one per path in the process. Read from memory after the first time, edited one at a time, written only when it differs; damaged bytes are refused or started over with a copy beside; its changes are a stream of the new value |

public enum WhenDamaged: Sendable { case refuse, startOver }

public struct KeptForm<Value: Sendable>: Sendable {
    let encode: @Sendable (Value) throws -> Data
    let decode: @Sendable (Data) throws -> Value

    public init(encode: @escaping @Sendable (Value) throws -> Data, decode: @escaping @Sendable (Data) throws -> Value) {
        self.encode = encode
        self.decode = decode
    }

    public func namingDamage(_ name: @escaping @Sendable (any Error) -> any Error) -> Self {
        Self(encode: encode, decode: { [decode] in
            do { return try decode($0) } catch { throw name(error) }
        })
    }
}

extension KeptForm where Value == [String: JSONValue] {
    public static func object(pretty: Bool, check: @escaping @Sendable (Value) throws -> Void = { _ in }) -> Self {
        Self(encode: { try JSONValue.object($0).serializedData(pretty: pretty) }, decode: {
            guard case .object(let object) = try JSONValue.parse($0) else {
                throw PersistenceCoreError.ioFailure("The saved value is not a JSON object.")
            }
            try check(object)
            return object
        })
    }
}

extension KeptForm where Value: Codable {
    public static func json(_ formatting: JSONEncoder.OutputFormatting = [], iso8601: Bool = false,
                            check: @escaping @Sendable (Value) throws -> Void = { _ in }) -> Self {
        Self(encode: {
            let encoder = JSONEncoder()
            encoder.outputFormatting = formatting
            if iso8601 { encoder.dateEncodingStrategy = .iso8601 }
            return try encoder.encode($0)
        }, decode: {
            let decoder = JSONDecoder()
            if iso8601 { decoder.dateDecodingStrategy = .iso8601 }
            let value = try decoder.decode(Value.self, from: $0)
            try check(value)
            return value
        })
    }
}

private let everyKept = Mutex<[String: any AnyObject & Sendable]>([:])

public final class Kept<Value: Sendable & Equatable>: Sendable {
    public let url: URL
    private let empty: Value
    private let form: KeptForm<Value>
    private let line = Mutex(())
    private let memory = Mutex<Value?>(nil)
    private let listeners = Mutex<[UUID: AsyncStream<Value>.Continuation]>([:])

    private init(_ url: URL, empty: Value, form: KeptForm<Value>) {
        self.url = url
        self.empty = empty
        self.form = form
    }

    public static func at(_ url: URL, empty: Value, form: KeptForm<Value>) -> Kept<Value> {
        let url = url.standardizedFileURL
        return everyKept.withLock { every in
            if let held = every[url.path] {
                guard let kept = held as? Kept<Value> else { preconditionFailure("Two owners keep different values at \(url.path)") }
                return kept
            }
            let kept = Kept(url, empty: empty, form: form)
            every[url.path] = kept
            return kept
        }
    }

    public func read(_ damaged: WhenDamaged = .refuse) throws -> Value {
        if let held = memory.withLock({ $0 }) { return held }
        return try line.withLock { _ in try load(damaged).value }
    }

    @discardableResult
    public func edit<Result: Sendable>(_ damaged: WhenDamaged = .refuse, _ change: (inout Value) throws -> Result) throws -> Result {
        try line.withLock { _ in
            let saved = try load(damaged)
            var next = saved.value
            let result = try change(&next)
            guard saved.damaged || next != saved.value else { return result }
            let bytes = try form.encode(next)
            let written = try form.decode(bytes)
            guard saved.damaged || written != saved.value else { return result }
            memory.withLock { $0 = nil }
            try DurableFiles.writeDataAtomicDurable(bytes, to: url, replacingDamaged: saved.damaged)
            memory.withLock { $0 = written }
            for listener in listeners.withLock({ Array($0.values) }) { listener.yield(written) }
            return result
        }
    }

    public func changes() -> AsyncStream<Value> {
        let id = UUID()
        let (stream, listener) = AsyncStream<Value>.makeStream(bufferingPolicy: .bufferingNewest(1))
        listeners.withLock { $0[id] = listener }
        listener.onTermination = { [weak self] _ in self?.listeners.withLock { $0[id] = nil } }
        return stream
    }

    private func load(_ damaged: WhenDamaged) throws -> (value: Value, damaged: Bool) {
        if let held = memory.withLock({ $0 }) { return (held, false) }
        let value: Value
        do {
            let bytes = try Data(contentsOf: url)
            do { value = try form.decode(bytes) }
            catch where damaged == .startOver {
                nativeLog("%@ is damaged and starts over; the next write keeps its bytes beside it: %@", url.path, String(describing: error))
                return (empty, true)
            }
        } catch let error as CocoaError where error.isFileAbsent {
            value = empty
        }
        memory.withLock { $0 = value }
        return (value, false)
    }
}
