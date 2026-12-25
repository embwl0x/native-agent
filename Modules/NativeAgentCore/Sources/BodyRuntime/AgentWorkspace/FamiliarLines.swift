import NativeAgentShared
import Foundation
import Synchronization
import PersistenceCore
import NativeAgentCore

// Blueprint: | `FamiliarLines.swift` | `FamiliarLines`, `mind/familiar.bin`: first encounters alone prime recall; met keys are appended, a later key wins, and the file is rewritten at twice its size, when old keys are let go or after an unfinished append |

public enum FamiliarLines {
    static let keep = 16_384

    private struct Met {
        var seen: [UInt64: UInt64] = [:]
        var saved: Int? = 0
    }

    private struct State {
        var roots: [String: Met] = [:]
        var tick: UInt64 = 0
    }

    private static let met = Mutex(State())

    static func url(_ dataRoot: URL) -> URL {
        dataRoot.appendingPathComponent("mind/familiar.bin")
    }

    static func unmet(_ lines: [String], besides known: [String], dataRoot: URL) throws -> [String] {
        let known = Set(known.map(key)), keyed = lines.map { (line: $0, id: key($0)) }
        return try met.withLock { state in
            let held = try kept(dataRoot, in: &state)
            var probed = known
            return keyed.filter { held.seen[$0.id] == nil && probed.insert($0.id).inserted }.map(\.line)
        }
    }

    @discardableResult
    public static func firstMet(_ lines: some Sequence<String>, dataRoot: URL) throws -> [String] {
        let keyed = lines.map { (line: $0, id: key($0)) }
        guard !keyed.isEmpty else { return [] }
        return try met.withLock { state in
            var held = try kept(dataRoot, in: &state)
            state.roots.removeValue(forKey: dataRoot.path)
            var fresh: [String] = [], touched: Set<UInt64> = []
            for (line, id) in keyed {
                state.tick += 1
                touched.insert(id)
                if held.seen.updateValue(state.tick, forKey: id) == nil { fresh.append(line) }
            }
            let evicts = held.seen.count > keep + keep / 8
            if evicts {
                for (key, _) in held.seen.sorted(by: { $0.value < $1.value }).prefix(held.seen.count - keep) {
                    held.seen.removeValue(forKey: key)
                }
            }
            do {
                if !evicts, let saved = held.saved, saved > 0, saved + touched.count <= keep * 2,
                   try append(ordered(touched, in: held.seen), after: saved, to: url(dataRoot)) {
                    held.saved = saved + touched.count
                } else {
                    try DurableFiles.writeDataAtomicDurable(bytes(ordered(held.seen.keys, in: held.seen)), to: url(dataRoot))
                    held.saved = held.seen.count
                }
            } catch { throw unavailable(error, dataRoot: dataRoot, effects: .unknown) }
            state.roots[dataRoot.path] = held
            return fresh
        }
    }

    static func key(_ line: String) -> UInt64 {
        let normalized = line.lowercased()
            .replacingOccurrences(of: "[0-9]+", with: "#", options: .regularExpression)
        return StableHash.fnv1a64(TextNormalization.collapseWhitespace(normalized))
    }

    private static func unavailable(_ error: any Error, dataRoot: URL, effects: ToolFailureError.Effects) -> ToolFailureError {
        ToolFailureError("Familiarity could not be read or saved: \(error.localizedDescription)",
            effects: effects, owner: url(dataRoot).path,
            instruction: "Preserve the complete eight-byte key sequence and repair its read/write access.", recovery: .repair)
    }

    private static func kept(_ dataRoot: URL, in state: inout State) throws -> Met {
        if let held = state.roots[dataRoot.path] { return held }
        do {
            let held = try read(dataRoot, tick: &state.tick)
            state.roots[dataRoot.path] = held
            return held
        } catch { throw unavailable(error, dataRoot: dataRoot, effects: .none) }
    }

    private static func read(_ dataRoot: URL, tick: inout UInt64) throws -> Met {
        let data: Data
        do { data = try Data(contentsOf: url(dataRoot)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return Met() }
        let count = data.count / MemoryLayout<UInt64>.size
        let keys: [UInt64] = unsafe data.withUnsafeBytes { raw in
            (0..<count).map { unsafe raw.loadUnaligned(fromByteOffset: $0 * 8, as: UInt64.self) }
        }
        var seen: [UInt64: UInt64] = [:]
        for key in keys {
            tick += 1
            seen[key] = tick
        }
        return Met(seen: seen, saved: data.count.isMultiple(of: MemoryLayout<UInt64>.size) ? count : nil)
    }

    private static func ordered(_ keys: some Sequence<UInt64>, in seen: [UInt64: UInt64]) -> [UInt64] {
        keys.sorted { seen[$0, default: 0] < seen[$1, default: 0] }
    }

    private static func bytes(_ keys: [UInt64]) -> Data {
        var data = Data(capacity: keys.count * 8)
        for key in keys { withUnsafeBytes(of: key) { unsafe data.append(contentsOf: $0) } }
        return data
    }

    private static func append(_ keys: [UInt64], after saved: Int, to file: URL) throws -> Bool {
        let handle: FileHandle
        do { handle = try FileHandle(forWritingTo: file) }
        catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile { return false }
        defer { try? handle.close() }
        guard try handle.seekToEnd() == UInt64(saved * MemoryLayout<UInt64>.size) else { return false }
        try handle.write(contentsOf: bytes(keys))
        return true
    }
}
