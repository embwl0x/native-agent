import CryptoKit
import Foundation
import Darwin
import NativeAgentShared
// Blueprint: | `DurableFiles+JSONL.swift` | Append and read checked JSONL |

extension DurableFiles {
    @concurrent public static func appendJSONL(_ record: JSONValue, to path: URL) async throws {
        try appendRecords([record], to: path, durable: false)
    }

    @concurrent public static func appendJSONLDurable(_ records: [JSONValue], to path: URL) async throws {
        try appendRecords(records, to: path, durable: true)
    }

    package struct AppendRevision: Sendable {
        package let before: SnapshotTailOpLog.FileStamp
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
        return try Self.appendBytes(payload, to: path, durable: durable, privateFile: true, trackingRevision: trackingRevision)
    }

    package static func serializeJSONL(_ records: [JSONValue]) throws -> Data {
        var payload: [UInt8] = []
        for record in records {
            try record.encode(into: &payload, pretty: false, ascii: true, indentLevel: 0, path: { "" })
            payload.append(0x0A)
        }
        return Data(payload)
    }

    @concurrent public static func readJSONL(_ path: URL) async throws -> [JSONValue] {
        let read = try mendingTornTail(path)
        guard read.report.isClean else {
            throw PersistenceCoreError.ioFailure("""
                JSONL evidence is incomplete at \(path.path): \(read.report.malformedLineCount) malformed row(s), \
                trailingPartial=\(read.report.trailingPartialLine). Repair the feed or use the reporting reader to retain its integrity receipt.
                """)
        }
        return read.rows
    }

    @concurrent public static func readJSONLReporting(_ path: URL) async throws -> (rows: [JSONValue], report: JSONLReadReport) {
        try mendingTornTail(path)
    }

    private static func mendingTornTail(_ path: URL) throws -> (rows: [JSONValue], report: JSONLReadReport) {
        let data: Data, stamp = SnapshotTailOpLog.fileStamp(path)
        do { data = try Data(contentsOf: path) }
        catch CocoaError.fileReadNoSuchFile { data = Data() }
        let read = decodeJSONL(data) { value, _ in value }
        guard read.report.trailingPartialLine, let stamp,
              let repaired = try FileLockScope.withHeldLock(on: path, {
                  let end = data.lastIndex(of: 0x0A).map { $0 + 1 } ?? 0
                  _ = try cut(path, to: end, from: stamp)
                  var report = read.report
                  report.trailingPartialLine = false
                  report.physicalLineCount -= 1
                  return (read.rows, report)
              }) else { return read }
        return repaired
    }

    public static func decodeJSONL<Row>(
        _ data: Data, row: (JSONValue, Int) -> Row?
    ) -> (rows: [Row], report: JSONLReadReport) {
        let bytes = data.bytes
        var rows: [Row] = []
        var malformed = 0, physical = 0, start = 0
        var trailingPartial = false
        while start < bytes.byteCount {
            var end = start
            while end < bytes.byteCount, bytes[end] != 0x0A { end += 1 }
            let line = bytes.extracting(start..<end)
            physical += 1
            do {
                let parsed = try JSONValue.parseUTF8(line)
                if let decoded = row(parsed, end - start + 1) { rows.append(decoded) }
                else { malformed += 1 }
            } catch {
                if end == bytes.byteCount, let _ = try? UTF8Span(validating: Span<UInt8>(viewing: line)) {
                    trailingPartial = true
                } else {
                    malformed += 1
                }
            }
            start = end + 1
        }
        return (rows, JSONLReadReport(
            malformedLineCount: malformed,
            trailingPartialLine: trailingPartial,
            physicalLineCount: physical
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
        let read = source ?? ([], 0, false)
        let tail = read.lines
        var rows: [JSONValue] = []
        rows.reserveCapacity(tail.count)
        var malformedJSONRowCount = 0
        for line in tail {
            if let _ = try? UTF8Span(validating: line.span), let row = try? JSONValue.parse(line) {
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
    ) throws -> (lines: [Data], bytesRead: Int, truncatedToByteWindow: Bool)? {
        guard limit > 0, maxBytes.map({ $0 > 0 }) ?? true else {
            return ([], 0, false)
        }
        let handle: FileHandle
        do { handle = try regularFileOnly ? openRegularFeed(path) : FileHandle(forReadingFrom: path) }
        catch let error as CocoaError where error.isFileAbsent { return nil }
        defer { try? handle.close() }
        let size = Int(try handle.seekToEnd())
        if size == 0 {
            return ([], 0, false)
        }

        let lowerBound = size - min(size, maxBytes ?? size)
        var offset = size
        var chunks: [Data] = []
        var delimitersNeeded = limit
        var fragment = false
        while offset > 0 {
            try Task.checkCancellation()
            let checkingBoundary = offset == lowerBound
            let count = checkingBoundary ? 1 : min(64 * 1024, offset - lowerBound)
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
            if checkingBoundary {
                fragment = chunk.first != 10
                break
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
                break
            }
            chunks.append(chunk)
        }
        var data = chunks.removeLast()
        for chunk in chunks.reversed() { data.append(chunk) }
        if fragment { data = data.drop { $0 != 10 }.dropFirst() }
        return (physicalJSONLLines(data), size - offset, lowerBound > 0)
    }
}
