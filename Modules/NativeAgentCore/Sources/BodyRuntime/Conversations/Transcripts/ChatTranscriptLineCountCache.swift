import Synchronization
import Foundation
import PersistenceCore
// Blueprint: | `ChatTranscriptLineCountCache.swift` | Validate line counts under the transcript lock and carry a known count across a verified single-row metadata edit |

final class ChatTranscriptLineCountCache: Sendable {
    private struct Entry {
        var stamp: SnapshotTailOpLog.FileStamp
        var count: Int
    }

    static let shared = ChatTranscriptLineCountCache()
    private static let capacity = 128

    private let entries = Mutex<[String: Entry]>([:])

    func verifiedStamp(at path: URL) -> SnapshotTailOpLog.FileStamp? {
        guard let stamp = SnapshotTailOpLog.fileStamp(path), stamp != .absent else { return nil }
        let key = path.path
        if entries.withLock({ $0[key]?.stamp == stamp }) { return stamp }
        guard let decoded = DurableFiles.cachedJSONL(path, at: stamp), decoded.report.isClean,
              decoded.rows.count == decoded.report.physicalLineCount else { return nil }
        entries.withLock { entries in
            makeRoom(&entries, for: key)
            entries[key] = Entry(stamp: stamp, count: decoded.rows.count)
        }
        return stamp
    }

    func carryCount(at path: URL, from previous: SnapshotTailOpLog.FileStamp, to written: SnapshotTailOpLog.FileStamp) -> Int? {
        let key = path.path
        return entries.withLock { entries in
            guard entries[key]?.stamp == previous else { return nil }
            entries[key]?.stamp = written
            return entries[key]?.count
        }
    }

    func count(at path: URL, recount: (URL) throws -> Int) throws -> Int {
        let key = path.path
        let before = SnapshotTailOpLog.fileStamp(path)
        if let before, before != .absent {
            let cached = entries.withLock { $0[key] }
            if let cached, cached.stamp == before {
                return cached.count
            }
        }
        let counted = try recount(path)
        entries.withLock { entries in
            if let before, before != .absent, let after = SnapshotTailOpLog.fileStamp(path), before == after {
                makeRoom(&entries, for: key)
                entries[key] = Entry(stamp: after, count: counted)
            } else {
                entries[key] = nil
            }
        }
        return counted
    }

    @discardableResult
    func record(count: Int, at path: URL) -> Int {
        let key = path.path
        entries.withLock { entries in
            if let stamp = SnapshotTailOpLog.fileStamp(path), stamp != .absent {
                makeRoom(&entries, for: key)
                entries[key] = Entry(stamp: stamp, count: count)
            } else {
                entries[key] = nil
            }
        }
        return count
    }

    private func makeRoom(_ entries: inout [String: Entry], for key: String) {
        if entries[key] == nil, entries.count >= Self.capacity, let evicted = entries.keys.first {
            entries.removeValue(forKey: evicted)
        }
    }
}
