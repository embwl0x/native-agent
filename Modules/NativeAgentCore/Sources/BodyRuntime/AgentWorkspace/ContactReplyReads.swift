import Synchronization
import Foundation
import PersistenceCore
import NativeAgentShared
import SenseCore
import NativeAgentCore
// Blueprint: | `ContactReplyReads.swift` | Retain checked acknowledgments of contact replies |

/// Fetches without read evidence stay unknown.
public enum ContactReplyReads {
    public struct Read: Codable, Sendable {
        public let session: String
        public let request: String
        public let run: String
        public let at: Date
        public let final: Bool?
        let textDigest: String?
        // Older rows stored character offsets.
        let delivered: [Range<Int>]?
        let deliveredBytes: [Range<Int>]?

        func byteCoverage(in text: String) -> RangeSet<Int> {
            if let deliveredBytes { return RangeSet(deliveredBytes) }
            let ranges: [Range<Int>] = (delivered ?? []).compactMap { range in
                guard range.lowerBound >= 0,
                      let start = text.index(text.startIndex, offsetBy: range.lowerBound, limitedBy: text.endIndex),
                      let end = text.index(start, offsetBy: range.count, limitedBy: text.endIndex) else { return nil }
                return text[..<start].utf8.count..<text[..<end].utf8.count
            }
            return RangeSet(ranges)
        }
    }
    private struct CachedReads: Sendable {
        let stamp: SnapshotTailOpLog.FileStamp
        let rows: [Read]
        let finalRunsBySession: [String: Set<String>]
    }
    private static let lock = Mutex(())
    private static let cache = Mutex<[String: CachedReads]>([:])
    public static func url(_ root: URL) -> URL { root.appendingPathComponent("agents/reply-reads.json") }
    public static func read(_ root: URL) throws -> [Read] {
        try loadCached(root).rows
    }
    package static func finalRunsBySession(_ root: URL) throws -> [String: Set<String>] {
        try loadCached(root).finalRunsBySession
    }
    private static func loadCached(_ root: URL) throws -> (rows: [Read], finalRunsBySession: [String: Set<String>]) {
        let file = url(root)
        let key = file.standardizedFileURL.path
        let before = SnapshotTailOpLog.fileStamp(file)
        if let before, case .present = before, let hit = cache.withLock({ $0[key] }), hit.stamp == before {
            return (hit.rows, hit.finalRunsBySession)
        }
        if before == .absent {
            cache.withLock { _ = $0.removeValue(forKey: key) }
            return ([], [:])
        }
        let rows: [Read]
        do { rows = try JSONDecoder().decode([Read].self, from: Data(contentsOf: file)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            cache.withLock { _ = $0.removeValue(forKey: key) }
            return ([], [:])
        }
        var bySession: [String: Set<String>] = [:]
        for row in rows where row.final == true {
            bySession[row.session, default: []].insert(row.run)
        }
        if let before, case .present = before, before == SnapshotTailOpLog.fileStamp(file) {
            cache.withLock { $0[key] = CachedReads(stamp: before, rows: rows, finalRunsBySession: bySession) }
        }
        return (rows, bySession)
    }
    public static func record(dataRoot: URL, session: String, request: String, run: String,
                              text: String, delivered: RangeSet<Int>) {
        guard !session.isEmpty, !request.isEmpty, !run.isEmpty else { return }
        let digest = SHA256Hex.of(Data(text.utf8))
        let complete = 0..<text.utf8.count
        lock.withLock { _ in
            do {
                let file = url(dataRoot)
                var rows = try read(dataRoot)
                let index = rows.lastIndex { $0.session == session && $0.request == request && $0.run == run }
                let previous = index.map { rows[$0] }.flatMap { $0.textDigest == digest ? $0 : nil }
                if previous?.final == true { return }
                let merged = (previous?.byteCoverage(in: text) ?? RangeSet()).union(delivered)
                let final = complete.isEmpty || merged.ranges.first == complete
                let coverage = final ? nil : Array(merged.ranges)
                if previous?.deliveredBytes == coverage, previous?.final == final { return }
                if let index { rows.remove(at: index) }
                rows.append(Read(session: session, request: request, run: run, at: Date(),
                                 final: final, textDigest: digest, delivered: nil, deliveredBytes: coverage))
                try SwiftNativePersistenceCore.writeDataAtomicDurable(JSONEncoder().encode(Array(rows.suffix(2048))), to: file)
            } catch {
                RepairOwed.owe(dataRoot, id: UUID().uuidString, kind: .run, operation: "contacts.reply_read", owner: url(dataRoot).path,
                    words: """
                        The reply was fetched, but its read record could not be saved: \(error.localizedDescription). Do not fetch it again to repair this \
                        record.
                        """,
                    tap: ToolFailureError.fileRepairInstruction(url(dataRoot), shape: "Preserve the Read array and repair its read/write access."))
            }
        }
    }
}
