import CryptoKit
import Foundation
import Darwin
import Synchronization
import NativeAgentShared
// Blueprint: | `DurableFiles+JSONL.swift` | Append and read checked JSONL, keeping decoded rows current across confirmed appends and single-row edits |

extension DurableFiles {
    @concurrent public static func appendJSONL(_ record: JSONValue, to path: URL) async throws {
        try appendRecords([record], to: path, durable: false)
    }

    @concurrent public static func appendJSONLDurable(_ records: [JSONValue], to path: URL) async throws {
        try appendRecords(records, to: path, durable: true)
    }

    package struct AppendRevision {
        let before: SnapshotTailOpLog.FileStamp
        package let after: SnapshotTailOpLog.FileStamp

        package func extended(_ stamp: SnapshotTailOpLog.FileStamp) -> Bool {
            if stamp == before { return true }
            if stamp == .absent, case .present(_, _, 0, _, _, _, _) = before { return true }
            return false
        }
    }

    @discardableResult
    package static func appendRecords(_ records: [JSONValue], to path: URL, durable: Bool,
                                      trackingRevision: Bool = false) throws -> AppendRevision? {
        guard !records.isEmpty else { return nil }
        let dir = path.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let payload = try Self.serializeJSONL(records)
        let revision = try Self.appendBytes(payload, to: path, durable: durable, privateFile: true, trackingRevision: true)
        if let revision, jsonlCache.withLock({ entries in
            entries.contains { $0.path == path && $0.stamp == revision.before && $0.read.endsWithNewline }
        }) {
            let added = Self.decodeJSONL(payload) { value, _ in value }
            jsonlCache.withLock { entries in
                guard added.report.isClean, let index = entries.firstIndex(where: {
                    $0.path == path && $0.stamp == revision.before && $0.read.endsWithNewline
                }) else { return }
                entries[index].read.rows += added.rows
                entries[index].read.report.physicalLineCount += added.report.physicalLineCount
                entries[index].stamp = revision.after
            }
        }
        return trackingRevision ? revision : nil
    }

    package static func serializeJSONL(_ records: [JSONValue]) throws -> Data {
        var payload = Data()
        for record in records {
            payload.append(try record.serializedData(pretty: false))
            payload.append(0x0A)
        }
        return payload
    }

    @concurrent public static func readJSONL(_ path: URL) async throws -> [JSONValue] {
        try readJSONL(path, at: nil, parse: nil).rows
    }

    package static func readJSONL(_ path: URL, at stamp: SnapshotTailOpLog.FileStamp?,
                                  parse: ((Data) throws -> JSONValue)? = nil) throws -> (rows: [JSONValue], stamp: SnapshotTailOpLog.FileStamp?) {
        let read = try readJSONLReporting(path, at: stamp, parse: parse)
        guard read.report.malformedLineCount == 0, !read.report.trailingPartialLine else {
            throw PersistenceCoreError.ioFailure("""
                JSONL evidence is incomplete at \(path.path): \(read.report.malformedLineCount) malformed row(s), \
                trailingPartial=\(read.report.trailingPartialLine). Repair the feed or use the reporting reader to retain its integrity receipt.
                """)
        }
        return (read.rows, read.stamp)
    }

    package typealias JSONLRead = (rows: [JSONValue], report: JSONLReadReport, endsWithNewline: Bool)
    private static let jsonlCache = Mutex<[(path: URL, stamp: SnapshotTailOpLog.FileStamp, base: SnapshotTailOpLog.FileStamp, read: JSONLRead)]>([])

    package static func cachedJSONL(_ path: URL, at stamp: SnapshotTailOpLog.FileStamp?)
        -> (rows: [JSONValue], report: JSONLReadReport, base: SnapshotTailOpLog.FileStamp)? {
        guard let stamp else { return nil }
        return jsonlCache.withLock { entries in
            guard let index = entries.firstIndex(where: { $0.path == path && $0.stamp == stamp }) else { return nil }
            let hit = entries.remove(at: index)
            entries.append(hit)
            return (hit.read.rows, hit.read.report, hit.base)
        }
    }

    package static func cacheJSONL(_ read: JSONLRead, for path: URL, at stamp: SnapshotTailOpLog.FileStamp?) {
        guard read.report.isClean, let stamp, stamp == SnapshotTailOpLog.fileStamp(path) else { return }
        jsonlCache.withLock { entries in
            entries.removeAll { $0.path == path }
            entries.append((path, stamp, stamp, read))
            if entries.count > 4 { entries.removeFirst() }
        }
    }

    package static func updateCachedJSONL(_ path: URL, from before: SnapshotTailOpLog.FileStamp,
                                          to written: SnapshotTailOpLog.FileStamp, fromEnd: Int,
                                          original: JSONValue, replacement: Data) -> Bool {
        guard let parsed = try? JSONValue.parseUTF8(replacement.bytes) else { return false }
        return jsonlCache.withLock { entries in
            guard let i = entries.firstIndex(where: { $0.path == path && $0.stamp == before }),
                  entries[i].read.report.isClean, entries[i].read.rows.count == entries[i].read.report.physicalLineCount,
                  entries[i].read.rows.indices.contains(fromEnd) else { return false }
            let index = entries[i].read.rows.count - 1 - fromEnd
            guard entries[i].read.rows[index] == original else { return false }
            entries[i].read.rows[index] = parsed
            entries[i].stamp = written
            return true
        }
    }

    @concurrent public static func readJSONLReporting(_ path: URL) async throws -> (rows: [JSONValue], report: JSONLReadReport) {
        let stamp = SnapshotTailOpLog.fileStamp(path)
        if let hit = cachedJSONL(path, at: stamp) { return (hit.rows, hit.report) }
        let read = try readJSONLReporting(path, at: nil, parse: nil)
        cacheJSONL((read.rows, read.report, read.endsWithNewline), for: path, at: stamp)
        return (read.rows, read.report)
    }

    private static func readJSONLReporting(_ path: URL, at stamp: SnapshotTailOpLog.FileStamp?,
                                           parse: ((Data) throws -> JSONValue)?) throws
        -> (rows: [JSONValue], report: JSONLReadReport, stamp: SnapshotTailOpLog.FileStamp?, endsWithNewline: Bool) {
        let data: Data
        do { data = try Data(contentsOf: path) }
        catch CocoaError.fileReadNoSuchFile { data = Data() }
        let read = Self.decodeJSONL(data, parse: parse) { value, _ in value }
        if let stamp, stamp != SnapshotTailOpLog.fileStamp(path) {
            throw PersistenceCoreError.ioFailure("Transcript changed while reading \(path.path)")
        }
        if read.report.trailingPartialLine,
           let repaired = try FileLockScope.withHeldLock(at: path.path + ".lock", {
               let complete = Data(data[..<(data.lastIndex(of: 0x0A).map { data.index(after: $0) } ?? data.startIndex)])
               let repairedStamp = try Self.writeDataAtomicDurable(complete, to: path, trackingRevision: stamp != nil)
               var report = read.report
               report.trailingPartialLine = false
               report.physicalLineCount -= 1
               return (read.rows, report, repairedStamp, complete.last == 0x0A)
           }) {
            return repaired
        }
        return (read.rows, read.report, stamp, data.last == 0x0A)
    }

    public static func decodeJSONL<Row>(
        _ data: Data, row: (JSONValue, Int) -> Row?
    ) -> (rows: [Row], report: JSONLReadReport) {
        decodeJSONL(data, parse: nil, row: row)
    }

    private static func decodeJSONL<Row>(
        _ data: Data, parse: ((Data) throws -> JSONValue)?, row: (JSONValue, Int) -> Row?
    ) -> (rows: [Row], report: JSONLReadReport) {
        let lines = physicalJSONLLines(data)
        let endsWithNewline = data.last == 0x0A
        var rows: [Row] = []
        rows.reserveCapacity(lines.count)
        var malformed = 0
        var trailingPartial = false
        for (index, line) in lines.enumerated() {
            do {
                _ = try UTF8Span(validating: line.span)
            } catch {
                malformed += 1
                continue
            }
            do {
                let parsed = if let parse { try parse(line) } else { try JSONValue.parseUTF8(line.bytes) }
                if let decoded = row(parsed, line.count + 1) { rows.append(decoded) }
                else { malformed += 1 }
            } catch CocoaError.fileReadCorruptFile {
                malformed += 1
            } catch {
                if index == lines.count - 1 && !endsWithNewline {
                    trailingPartial = true
                } else {
                    malformed += 1
                }
            }
        }
        return (rows, JSONLReadReport(
            malformedLineCount: malformed,
            trailingPartialLine: trailingPartial,
            physicalLineCount: lines.count
        ))
    }

    package static func physicalJSONLLines(_ data: Data) -> [Data] {
        var lines = data.split(separator: 0x0A, omittingEmptySubsequences: false)
        if lines.last?.isEmpty == true { lines.removeLast() }
        return lines
    }

    @concurrent public static func appendJSONLDurable(_ record: JSONValue, to path: URL) async throws {
        try appendRecords([record], to: path, durable: true)
    }

    public struct JSONLTailReadReceipt: Sendable {
        public let rows: [JSONValue]
        public let physicalRowsScanned: Int
        public let malformedJSONRowCount: Int
        public let bytesRead: Int
        public let truncatedToByteWindow: Bool
        package let sourcePresent: Bool

        public init(
            rows: [JSONValue],
            physicalRowsScanned: Int,
            malformedJSONRowCount: Int,
            bytesRead: Int,
            truncatedToByteWindow: Bool,
            sourcePresent: Bool = true
        ) {
            self.rows = rows
            self.physicalRowsScanned = physicalRowsScanned
            self.malformedJSONRowCount = malformedJSONRowCount
            self.bytesRead = bytesRead
            self.truncatedToByteWindow = truncatedToByteWindow
            self.sourcePresent = sourcePresent
        }
    }

    public static func tailJSONL(_ path: URL, limit: Int, maxBytes: Int?) async throws -> [JSONValue] {
        let receipt = try await tailJSONLReadReceipt(path, limit: limit, maxBytes: maxBytes)
        guard receipt.malformedJSONRowCount == 0 else {
            throw PersistenceCoreError.ioFailure("""
                JSONL tail evidence is incomplete at \(path.path): \(receipt.malformedJSONRowCount) malformed row(s). Repair the feed or use the \
                receipt reader to disclose the source gap.
                """)
        }
        return receipt.rows
    }

    @concurrent public static func tailJSONLReadReceipt(
        _ path: URL,
        limit: Int,
        maxBytes: Int?,
        regularFileOnly: Bool = false
    ) async throws -> JSONLTailReadReceipt {
        let source = try Self.tailPhysicalLines(path, limit: limit, maxBytes: maxBytes, regularFileOnly: regularFileOnly)
        let read = source ?? ([], 0, false, false)
        let tail = read.lines.dropFirst(read.leadingFragment ? 1 : 0)
        var rows: [JSONValue] = []
        rows.reserveCapacity(tail.count)
        var malformedJSONRowCount = 0
        for line in tail {
            if String(data: line, encoding: .utf8) != nil, let row = try? JSONValue.parse(line) {
                rows.append(row)
            } else {
                malformedJSONRowCount += 1
            }
        }
        return JSONLTailReadReceipt(
            rows: rows,
            physicalRowsScanned: tail.count,
            malformedJSONRowCount: malformedJSONRowCount,
            bytesRead: read.bytesRead,
            truncatedToByteWindow: read.truncatedToByteWindow,
            sourcePresent: source != nil
        )
    }

    public static func tailPhysicalLines(
        _ path: URL,
        limit: Int,
        maxBytes: Int?,
        regularFileOnly: Bool = false
    ) throws -> (lines: [Data], bytesRead: Int, truncatedToByteWindow: Bool, leadingFragment: Bool)? {
        guard limit > 0, maxBytes.map({ $0 > 0 }) ?? true else {
            return ([], 0, false, false)
        }
        let handle: FileHandle
        do { handle = try regularFileOnly ? openRegularFeed(path) : FileHandle(forReadingFrom: path) }
        catch let error as CocoaError where error.isFileAbsent { return nil }
        defer { try? handle.close() }
        let size = Int(try handle.seekToEnd())
        if size == 0 {
            return ([], 0, false, false)
        }

        let toRead: Int
        let seekFromEnd: Bool
        if let maxBytes, size > maxBytes {
            toRead = maxBytes
            seekFromEnd = true
        } else {
            toRead = size
            seekFromEnd = false
        }

        let lowerBound = size - toRead
        var offset = size
        var chunks: [Data] = []
        var delimitersNeeded = limit
        var foundStart = false
        while offset > lowerBound {
            try Task.checkCancellation()
            let count = min(64 * 1024, offset - lowerBound)
            offset -= count
            var chunk = Data(count: count)
            try unsafe chunk.withUnsafeMutableBytes { raw in
                var filled = 0
                while filled < count {
                    let n = unsafe pread(handle.fileDescriptor, raw.baseAddress!.advanced(by: filled),
                                  count - filled, off_t(offset + filled))
                    if n < 0 && errno == EINTR { continue }
                    guard n > 0 else {
                        throw PersistenceCoreError.ioFailure("Cannot read tail at \(path.path): \(n == 0 ? "file shortened" : unsafe String(cString: strerror(errno)))")
                    }
                    filled += n
                }
            }
            let skipFinalLF = chunks.isEmpty && chunk.last == 10
            let start = unsafe chunk.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Int? in
                var end = raw.count - (skipFinalLF ? 1 : 0)
                while end >= 16 {
                    let begin = end - 16
                    let block = unsafe raw.loadUnaligned(fromByteOffset: begin, as: SIMD16<UInt8>.self)
                    let matches = block .== SIMD16<UInt8>(repeating: 10)
                    let count = Int(SIMD16<UInt8>(repeating: 0).replacing(with: 1, where: matches).wrappedSum())
                    if count >= delimitersNeeded { break }
                    delimitersNeeded -= count
                    end = begin
                }
                while end > 0 {
                    end -= 1
                    if unsafe raw[end] == 10 {
                        delimitersNeeded -= 1
                        if delimitersNeeded == 0 { return end + 1 }
                    }
                }
                return nil
            }
            if let start {
                chunks.append(chunk[start...])
                foundStart = true
                break
            }
            chunks.append(chunk)
        }
        var data = Data()
        for chunk in chunks.reversed() { data.append(chunk) }
        var parts = data.split(separator: 0x0A, omittingEmptySubsequences: false)
        if parts.last?.isEmpty == true { parts.removeLast() }
        return (parts.map { Data($0) }, size - offset, seekFromEnd,
                offset > 0 && !foundStart && !parts.isEmpty)
    }

}
