import NativeAgentShared
import Foundation
import Synchronization
import PersistenceCore
import NativeAgentCore

// Blueprint: | `FamiliarLines.swift` | `FamiliarLines`, `mind/familiar.bin`: first encounters alone prime recall |

public enum FamiliarLines {
    static let keep = 16_384
    private static let met = Mutex<(roots: [String: [UInt64: UInt64]], tick: UInt64)>(([:], 0))

    static func url(_ dataRoot: URL) -> URL {
        dataRoot.appendingPathComponent("mind/familiar.bin")
    }

    @discardableResult
    public static func firstMet(_ lines: some Sequence<String>, dataRoot: URL, recording: Bool = true) throws -> [String] {
        try met.withLock { state in
            var writing = false
            do {
                var seen: [UInt64: UInt64]
                if let kept = state.roots[dataRoot.path] { seen = kept }
                else { seen = try read(dataRoot, tick: &state.tick) }
                var fresh: [String] = []
                guard recording else {
                    var probed: Set<UInt64> = []
                    for line in lines {
                        let id = key(line)
                        if seen[id] == nil, probed.insert(id).inserted { fresh.append(line) }
                    }
                    return fresh
                }
                let before = state.tick
                for line in lines {
                    state.tick += 1
                    if seen.updateValue(state.tick, forKey: key(line)) == nil { fresh.append(line) }
                }
                let prune = seen.count > keep + keep / 8
                if prune {
                    for (key, _) in seen.sorted(by: { $0.value < $1.value }).prefix(seen.count - keep) {
                        seen.removeValue(forKey: key)
                    }
                }
                if state.tick != before || prune {
                    writing = true
                    try write(dataRoot, seen)
                }
                state.roots[dataRoot.path] = seen
                return fresh
            } catch {
                if writing { state.roots.removeValue(forKey: dataRoot.path) }
                throw ToolFailureError("Familiarity could not be read or saved: \(error.localizedDescription)",
                    effects: writing ? .unknown : .none, owner: url(dataRoot).path,
                    instruction: "Preserve the complete eight-byte key sequence and repair its read/write access.", recovery: .repair)
            }
        }
    }

    static func key(_ line: String) -> UInt64 {
        let normalized = line.lowercased()
            .replacingOccurrences(of: "[0-9]+", with: "#", options: .regularExpression)
        return StableHash.fnv1a64(TextNormalization.collapseWhitespace(normalized))
    }

    private static func read(_ dataRoot: URL, tick: inout UInt64) throws -> [UInt64: UInt64] {
        let data: Data
        do { data = try Data(contentsOf: url(dataRoot)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return [:] }
        guard data.count.isMultiple(of: MemoryLayout<UInt64>.size) else { throw CocoaError(.fileReadCorruptFile) }
        let keys: [UInt64] = unsafe data.withUnsafeBytes { raw in
            stride(from: 0, to: raw.count, by: 8).map { unsafe raw.loadUnaligned(fromByteOffset: $0, as: UInt64.self) }
        }
        var seen: [UInt64: UInt64] = [:]
        for key in keys {
            tick += 1
            seen[key] = tick
        }
        return seen
    }

    private static func write(_ dataRoot: URL, _ seen: [UInt64: UInt64]) throws {
        var data = Data(capacity: seen.count * 8)
        for (key, _) in seen.sorted(by: { $0.value < $1.value }) {
            withUnsafeBytes(of: key) { unsafe data.append(contentsOf: $0) }
        }
        try DurableFiles.writeDataAtomicDurable(data, to: url(dataRoot))
    }
}
