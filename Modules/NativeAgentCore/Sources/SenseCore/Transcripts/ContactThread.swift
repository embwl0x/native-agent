import Foundation
import NativeAgentShared
import Darwin
import Synchronization
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ContactThread.swift` | Locked contact transcript storage, lookup and append operations |

public enum ContactThread {

    public static func decodeRow(_ data: Data) throws -> [String: JSONValue] {
        do {
            guard case .object(let fields) = try JSONValue.parseUTF8(data.bytes) else { throw CocoaError(.fileReadCorruptFile) }
            return fields
        } catch where data.contains(0) {
            throw CocoaError(.fileReadCorruptFile)
        }
    }

    private struct RunIndex {
        var stamp: SnapshotTailOpLog.FileStamp
        var ids: Set<String>
    }

    private static let runIndices = Mutex<[String: RunIndex]>([:])

    public static func append(_ row: JSONValue, to path: URL,
                              uniqueRunID: String? = nil) async throws {
        try await DurableFiles.withFileLock(path) {
            let key = path.standardizedFileURL.path
            var index = runIndices.withLock { $0.removeValue(forKey: key) }
            if let cached = index {
                let duplicate = uniqueRunID.map(cached.ids.contains) == true
                if cached.stamp != SnapshotTailOpLog.fileStamp(path) {
                    index = nil
                } else if duplicate {
                    runIndices.withLock { $0[key] = cached }
                    return
                }
            }
            if let uniqueRunID, index == nil {
                guard let stamp = SnapshotTailOpLog.fileStamp(path) else {
                    throw PersistenceCoreError.ioFailure("Cannot inspect transcript at \(path.path)")
                }
                let read = try DurableFiles.readJSONL(path, at: stamp) { .object(try decodeRow($0)) }
                let ids = Set(read.rows.compactMap { $0.objectValue?["runId"]?.stringValue })
                guard let revision = read.stamp, revision == SnapshotTailOpLog.fileStamp(path) else {
                    throw PersistenceCoreError.ioFailure("Transcript changed while reading \(path.path)")
                }
                index = RunIndex(stamp: revision, ids: ids)
                if ids.contains(uniqueRunID) {
                    runIndices.withLock { $0[key] = index }
                    return
                }
            }
            let written = try DurableFiles.appendRecords([row], to: path, durable: true,
                                                                     trackingRevision: index != nil)
            if let written, let stamp = index?.stamp, written.extended(stamp) {
                if let id = row.objectValue?["runId"]?.stringValue { index?.ids.insert(id) }
                index?.stamp = written.after
                runIndices.withLock { $0[key] = index }
            }
        }
    }

    public static func replace(_ bytes: Data, to path: URL) throws {
        try CredentialFileLock.withLock(path) {
            try DurableFiles.writeDataAtomicDurable(bytes, to: path)
            _ = chmod(path.path, 0o600)
            runIndices.withLock { $0[path.standardizedFileURL.path] = nil }
        }
    }

    public static func editingRow(in bytes: Data,
                                  matching: ([String: JSONValue]) -> Bool,
                                  replacement: ([String: JSONValue]) throws -> [JSONValue]) throws -> Data? {
        var lines = bytes.split(separator: 10, omittingEmptySubsequences: false).map { Data($0) }
        for index in lines.indices.reversed() {
            guard case .object(let row)? = try? JSONValue.parse(lines[index]), matching(row) else { continue }
            lines[index] = Data(try replacement(row).map { try $0.serialize(pretty: false) }.joined(separator: "\n").utf8)
            var edited = Data()
            for i in lines.indices {
                if i > 0 { edited.append(10) }
                edited.append(lines[i])
            }
            return edited
        }
        return nil
    }

    @discardableResult
    public static func replace(_ rows: [JSONValue], to path: URL) throws -> Data {
        let bytes = try DurableFiles.serializeJSONL(rows)
        try replace(bytes, to: path)
        DurableFiles.cacheJSONL((rows, JSONLReadReport(physicalLineCount: rows.count), true), for: path,
                                at: SnapshotTailOpLog.fileStamp(path))
        return bytes
    }

    @concurrent package static func upsertApprovalReceipt(
        at path: URL, approvalID: String, recoveredAt: String?,
        makeRow: @Sendable ([String: JSONValue]?) throws -> JSONValue
    ) async throws {
        try await DurableFiles.withFileLock(path) {
            var bytes: Data
            do { bytes = try Data(contentsOf: path) }
            catch let error as CocoaError where error.isFileAbsent { bytes = Data() }
            let parsed = decodeWithOffsets(bytes, baseOffset: 0)
            guard parsed.malformed == 0 else {
                throw PersistenceCoreError.ioFailure("Approval receipt could not be saved because transcript evidence is incomplete at \(path.path).")
            }
            if parsed.trailingPartial {
                bytes.removeSubrange(Int(parsed.offsets.last ?? 0)..<bytes.endIndex)
            }
            func start(of index: Int) -> Int { index == 0 ? bytes.startIndex : Int(parsed.offsets[index - 1]) }
            let existing = parsed.rows.firstIndex { $0.objectValue?["metadata"]?.objectValue?["approvalId"] == .string(approvalID) }
            let row = try makeRow(existing.flatMap { parsed.rows[$0].objectValue })
            if let existing {
                if parsed.rows[existing] != row {
                    let end = Int(parsed.offsets[existing])
                    let terminated = bytes[end - 1] == transcriptLineFeed
                    let oldRow = transcriptRowBytes(bytes[start(of: existing)..<(terminated ? end - 1 : end)], terminated: terminated)
                    bytes.replaceSubrange(oldRow.startIndex..<oldRow.endIndex, with: try row.serializedData(pretty: false))
                } else if !parsed.trailingPartial { return }
                try replace(bytes, to: path)
            } else if let date = recoveredAt.flatMap(NativeTimestampFormat.parseISO8601FractionalFirst),
                      let newer = parsed.rows.firstIndex(where: {
                          guard case .string(let stamp)? = $0.objectValue?["createdAt"],
                                let at = NativeTimestampFormat.parseISO8601FractionalFirst(stamp) else { return false }
                          return at > date
                      }) {
                let insertion = start(of: newer)
                bytes.insert(contentsOf: try DurableFiles.serializeJSONL([row]), at: insertion)
                try replace(bytes, to: path)
            } else if parsed.trailingPartial {
                bytes.append(try DurableFiles.serializeJSONL([row]))
                try replace(bytes, to: path)
            } else {
                try await append(row, to: path)
            }
        }
    }

    public struct Line: Sendable, Equatable {
        public var id: String
        public var role: String
        public var text: String
        public var timestamp: String?
        public var date: Date?
        public var at: Date { date ?? .distantPast }
        public var run: String?
        public let stamp: TranscriptRowStamp
        public var byPerson: Bool
        public var door: String?
        public var fetched = false
        public var answers: String?
        public var sendID: String?
        public var sendState: String?
        public var metadata: [String: JSONValue] = [:]
        public var speaker = ""
        public private(set) var provenanceFailure: String?
        public var mine: Bool { role == "assistant" || stamp.source == "self" }
        public var contact: Bool { stamp.contact && !mine }
        public var source: String? { contact ? stamp.source : nil }
        public var steeredBy: [String] { stamp.steeredBy }
        public var speakers: [String] { contact ? [source ?? "another agent"] : [] }
        public var human: Bool {
            provenanceFailure == nil && role == "user" && metadata["mechanicalKind"] == nil && !mine && !contact
                && JSONValue.objectOrEmpty(metadata["origin"])["authored"] != .string("agent")
        }

        public init(text: String, stamp: TranscriptRowStamp, id: String = "", role: String = "user") {
            self.id = id; self.role = role; self.text = text; self.stamp = stamp
            self.byPerson = false
        }

        public init(_ row: [String: JSONValue], role: String? = nil, text: String? = nil, timestamp: String? = nil, metadata: [String: JSONValue]? = nil) {
            let role = role ?? row["role"]?.stringValue ?? ""
            let metadata = metadata ?? JSONValue.objectOrEmpty(row["metadata"])
            let id = row["id"]?.stringValue ?? ""
            let failure = Self.provenanceFailure(in: row, metadata: metadata)
            self.init(text: text ?? row["content"]?.stringValue ?? "",
                      stamp: failure != nil ? .init(source: nil, steeredBy: [], contact: false) : row["stamp"] == nil
                        ? .of(id: id, role: role, metadata: metadata, rowSource: row["source"]?.stringValue)
                        : (TranscriptRowStamp(json: row["stamp"]) ?? .init(source: nil, steeredBy: [], contact: false)), id: id, role: role)
            self.metadata = metadata
            self.timestamp = timestamp ?? row["createdAt"]?.stringValue
            self.date = self.timestamp.flatMap(NativeTimestampFormat.parseISO8601FractionalFirst)
            self.run = row["runId"]?.stringValue
            self.byPerson = metadata["byPerson"] == .bool(true)
            self.answers = role == "user" ? JSONValue.objectOrEmpty(metadata["origin"])["replyTo"]?.stringValue.flatMap {
                $0.hasPrefix("agent-conversation:") ? String($0.dropFirst("agent-conversation:".count)) : nil
            } : nil
            self.sendID = role == "assistant" ? metadata["dotClientUserMessageID"]?.stringValue : nil
            self.sendState = metadata["sendState"]?.stringValue
            if let failure {
                self.provenanceFailure = "Transcript row \(id.isEmpty ? "<missing id>" : id): \(failure). Repair its saved provenance before reading it."
                self.text = ""
                self.byPerson = false
                nativeLog("Transcript row %@ unavailable: %@", id, failure)
            }
        }

        public init?(jsonl data: Data) {
            guard let row = try? ContactThread.decodeRow(data),
                  case .string? = row["content"] else { return nil }
            self.init(row)
        }

        private static func provenanceFailure(in row: [String: JSONValue], metadata: [String: JSONValue]) -> String? {
            if let stamp = row["stamp"], TranscriptRowStamp(json: stamp) == nil { return "saved stamp is malformed" }
            if let source = row["source"], case .string = source {} else if row["source"] != nil { return "saved source is not text" }
            for key in ["byPerson", "unattested"] {
                if let value = metadata[key], case .bool = value {} else if metadata[key] != nil { return "\(key) is not a Boolean" }
            }
            if let value = row["metadata"] {
                switch value {
                case .object: break
                default: return "saved metadata is not an object"
                }
            }
            for key in ["origin", "envelope"] {
                guard let value = metadata[key] else { continue }
                let fields: [String: JSONValue]
                switch value {
                case .object(let object): fields = object
                default: return "\(key) is not an object"
                }
                for name in ["agent", "userId", "surface", "replyTo", "authored"] {
                    if let field = fields[name], case .string = field {} else if fields[name] != nil { return "\(key).\(name) is not text" }
                }
            }
            if let sources = metadata["untrusted_sources"] {
                guard case .array(let values) = sources,
                      values.allSatisfy({ if case .string = $0 { true } else { false } }) else { return "untrusted_sources is malformed" }
            }
            return nil
        }
    }

    public enum TextStyle { case verbatim, log, thread }

    public static func read(_ handle: FileHandle, from offset: UInt64, bytes: Int? = nil) throws -> Data? {
        try handle.seek(toOffset: offset)
        if let bytes { return try handle.read(upToCount: bytes) }
        return try handle.readToEnd()
    }

    package static let transcriptLineFeed: UInt8 = 0x0A

    package static func transcriptRowBytes<Bytes: BidirectionalCollection>(
        _ bytes: Bytes, terminated: Bool
    ) -> Bytes.SubSequence where Bytes.Element == UInt8 {
        terminated && bytes.last == 0x0D ? bytes.dropLast() : bytes[...]
    }

    package static func splitTranscriptLines<Row>(
        _ text: String,
        decode: (String.UTF8View.SubSequence) throws -> Row?
    ) rethrows -> [Row] {
        let bytes = text.utf8
        var rows: [Row] = []
        for part in bytes.split(separator: transcriptLineFeed) {
            let line = transcriptRowBytes(part, terminated: part.endIndex != bytes.endIndex)
            if !line.isEmpty, let row = try decode(line) { rows.append(row) }
        }
        return rows
    }

    private struct CachedLog: Sendable {
        var stamp: SnapshotTailOpLog.FileStamp
        var offset: UInt64
        var boundary: Data
        var endsWithNewline: Bool
        var rows: [JSONValue]
        var rowEndOffsets: [UInt64]
    }

    private struct LogCache: Sendable {
        var entries: [String: CachedLog] = [:]
        var order: [String] = []
    }

    private static let logCache = Mutex(LogCache())
    private static let maxCachedLogs = 64

    package typealias CheckedRows = (rows: [JSONValue], newlineRevision: SnapshotTailOpLog.FileStamp?, incremental: Bool)

    @concurrent package static func readCheckedRows(at path: URL, after previous: SnapshotTailOpLog.FileStamp?) async throws -> CheckedRows {
        let loaded = try readLog(at: path) ?? readLog(at: path)
        guard let log = loaded else {
            throw PersistenceCoreError.ioFailure("Transcript changed while reading \(path.path)")
        }
        if case .present(let dev, let ino, let prevSize, _, _, _, _)? = previous,
           case .present(let curDev, let curIno, let curSize, _, _, _, _)? = log.newlineRevision,
           dev == curDev, ino == curIno, prevSize > 0, prevSize < curSize,
           let idx = binarySearchOffset(log.rowEndOffsets, target: UInt64(prevSize)) {
            return (Array(log.rows[(idx + 1)...]), log.newlineRevision, true)
        }
        return (log.rows, log.newlineRevision, false)
    }

    @concurrent package static func readCheckedRows(at path: URL, matching revision: SnapshotTailOpLog.FileStamp) async throws -> [JSONValue] {
        guard let log = try readLog(at: path, matching: revision) else {
            throw PersistenceCoreError.ioFailure("Transcript changed while reading \(path.path)")
        }
        return log.rows
    }

    private static func readLog(at path: URL, matching expected: SnapshotTailOpLog.FileStamp? = nil) throws
        -> (rows: [JSONValue], rowEndOffsets: [UInt64], newlineRevision: SnapshotTailOpLog.FileStamp?)? {
        let key = path.standardizedFileURL.path
        let cached = expected == nil ? logCache.withLock { $0.entries[key] } : nil
        if let cached, let fast = regularFileRevision(at: path), cached.stamp == fast {
            return (cached.rows, cached.rowEndOffsets, cached.endsWithNewline ? fast : nil)
        }
        let fd = open(path.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { _ = close(fd) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        var info = stat()
        guard unsafe fstat(fd, &info) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        guard (info.st_mode & S_IFMT) == S_IFREG, info.st_size >= 0 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let revision = SnapshotTailOpLog.FileStamp(info)
        guard expected == nil || revision == expected else { return nil }
        let fileSize = UInt64(info.st_size)
        if let cached,
           case .present(let dev, let ino, _, _, _, _, _) = cached.stamp,
           dev == info.st_dev, ino == info.st_ino,
           cached.offset > 0, cached.offset < fileSize,
           cached.boundary.count <= Int(cached.offset),
           try read(handle, from: cached.offset - UInt64(cached.boundary.count), bytes: cached.boundary.count) == cached.boundary {
            guard let count = Int(exactly: fileSize - cached.offset) else { throw CocoaError(.fileReadTooLarge) }
            let tail = try read(handle, from: cached.offset, bytes: count) ?? Data()
            guard tail.count == count else { return nil }
            let current = regularFileRevision(at: path)
            let grew = appended(to: revision, now: current)
            guard revision == current || grew else { return nil }
            let committed = grew ? committedRows(tail) : tail
            let parsed = decodeWithOffsets(committed, baseOffset: cached.offset)
            guard parsed.malformed == 0, !parsed.trailingPartial else {
                throw PersistenceCoreError.ioFailure("""
                    JSONL evidence is incomplete at \(path.path): \(parsed.malformed) malformed row(s), \
                    trailingPartial=\(parsed.trailingPartial).
                    """)
            }
            let combinedRows = cached.rows + parsed.rows
            let combinedOffsets = cached.rowEndOffsets + parsed.offsets
            let endsWithNewline = committed.count == tail.count && tail.last == 0x0A
            if endsWithNewline {
                let entry = CachedLog(stamp: revision, offset: fileSize, boundary: lastLineBoundary(in: tail),
                                      endsWithNewline: true, rows: combinedRows, rowEndOffsets: combinedOffsets)
                storeLog(entry, for: key)
            }
            return (combinedRows, combinedOffsets, endsWithNewline ? revision : nil)
        }
        guard let count = Int(exactly: fileSize) else { throw CocoaError(.fileReadTooLarge) }
        let data = count == 0 ? Data() : (try read(handle, from: 0, bytes: count) ?? Data())
        guard data.count == count else { return nil }
        let current = regularFileRevision(at: path)
        let grew = expected == nil && appended(to: revision, now: current)
        guard revision == current || revision == SnapshotTailOpLog.fileStamp(path) || grew else { return nil }
        let committed = grew ? committedRows(data) : data
        let parsed = decodeWithOffsets(committed, baseOffset: 0)
        guard parsed.malformed == 0, !parsed.trailingPartial else {
            throw PersistenceCoreError.ioFailure("""
                JSONL evidence is incomplete at \(path.path): \(parsed.malformed) malformed row(s), \
                trailingPartial=\(parsed.trailingPartial).
                """)
        }
        let whole = committed.count == data.count
        let endsWithNewline = data.last == 0x0A
        let settled = (revision == current || grew) && whole && endsWithNewline
        if expected == nil, whole {
            let report = JSONLReadReport(malformedLineCount: 0, trailingPartialLine: false, physicalLineCount: parsed.rows.count)
            DurableFiles.cacheJSONL((parsed.rows, report, endsWithNewline), for: path, at: revision)
            if settled {
                let entry = CachedLog(stamp: revision, offset: fileSize, boundary: lastLineBoundary(in: data),
                                      endsWithNewline: true, rows: parsed.rows, rowEndOffsets: parsed.offsets)
                storeLog(entry, for: key)
            }
        }
        return (parsed.rows, parsed.offsets, settled ? revision : nil)
    }

    private static func appended(to revision: SnapshotTailOpLog.FileStamp, now current: SnapshotTailOpLog.FileStamp?) -> Bool {
        guard case .present(let device, let inode, let size, _, _, _, _) = revision,
              case .present(let nowDevice, let nowInode, let nowSize, _, _, _, _)? = current else { return false }
        return device == nowDevice && inode == nowInode && nowSize > size
    }

    private static func committedRows(_ data: Data) -> Data {
        guard data.last != transcriptLineFeed else { return data }
        return data.lastIndex(of: transcriptLineFeed).map { Data(data[...$0]) } ?? Data()
    }

    private static func decodeWithOffsets(_ data: Data, baseOffset: UInt64)
        -> (rows: [JSONValue], offsets: [UInt64], malformed: Int, trailingPartial: Bool) {
        var lines = data.split(separator: transcriptLineFeed, omittingEmptySubsequences: false)
        if lines.last?.isEmpty == true { lines.removeLast() }
        let endsWithNewline = data.last == transcriptLineFeed
        var rows: [JSONValue] = []
        var offsets: [UInt64] = []
        rows.reserveCapacity(lines.count)
        offsets.reserveCapacity(lines.count)
        var malformed = 0
        var trailingPartial = false
        var cursor = baseOffset
        for (index, bytes) in lines.enumerated() {
            let hasNL = index < lines.count - 1 || endsWithNewline
            let lineEnd = cursor + UInt64(bytes.count) + (hasNL ? 1 : 0)
            cursor = lineEnd
            let line = transcriptRowBytes(bytes, terminated: hasNL)
            do {
                _ = try UTF8Span(validating: line.span)
            } catch {
                malformed += 1
                continue
            }
            do {
                rows.append(try JSONValue.parseUTF8(line.bytes))
                offsets.append(lineEnd)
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
        return (rows, offsets, malformed, trailingPartial)
    }

    private static func lastLineBoundary(in data: Data) -> Data {
        guard !data.isEmpty else { return Data() }
        let preceding = data.dropLast()
        if let newline = preceding.lastIndex(of: 0x0A) {
            return Data(data[data.index(after: newline)...])
        }
        return data
    }

    private static func binarySearchOffset(_ offsets: [UInt64], target: UInt64) -> Int? {
        var low = 0
        var high = offsets.count
        while low < high {
            let mid = low + (high - low) / 2
            let value = offsets[mid]
            if value == target { return mid }
            if value < target { low = mid + 1 } else { high = mid }
        }
        return nil
    }

    private static func storeLog(_ entry: CachedLog, for key: String) {
        logCache.withLock { state in
            if state.entries.updateValue(entry, forKey: key) != nil {
                state.order.removeAll { $0 == key }
            }
            state.order.append(key)
            if state.entries.count > maxCachedLogs {
                let oldest = state.order.removeFirst()
                state.entries.removeValue(forKey: oldest)
            }
        }
    }

    package static func regularFileRevision(at path: URL) -> SnapshotTailOpLog.FileStamp? {
        var info = stat()
        guard unsafe lstat(path.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        return SnapshotTailOpLog.FileStamp(info)
    }

    public static func project(_ rows: some Sequence<Line>, style: TextStyle = .verbatim, thread owner: String? = nil,
                               person: String = "the user", own: String = "you", names: [String: String] = [:],
                               contactPrefix: String = "", unlistedPeer: String? = nil, unattested: String? = nil,
                               answering: String? = nil) -> [Line] {
        var started: Set<String> = [], seen: Set<String> = []
        var lines = rows.filter { row in
            guard row.provenanceFailure == nil else { return false }
            guard let owner else { return true }
            guard !seen.contains(row.id) else { return false }
            let origin = JSONValue.objectOrEmpty(row.metadata["origin"]), envelope = JSONValue.objectOrEmpty(row.metadata["envelope"])
            if row.role == "user" {
                let peers: [JSONValue] = if case .array(let peers)? = origin["peerSources"] { peers } else { [] }
                guard envelope["surface"] == .string("agent-bridge") || origin["agent"] == .string(owner)
                    || peers.contains(.string("peer:" + owner)) else { return false }
                seen.insert(row.id)
                let handed = row.answers != nil || {
                    if case .string(let id)? = envelope["correlationId"] { return id.hasPrefix("dot-room:") }; return false
                }()
                if !handed, let run = row.run { started.insert(run) }
                return true
            }
            guard row.mine && (row.sendID != nil || row.run != nil) else { return false }
            seen.insert(row.id)
            return true
        }
        if owner != nil { lines = lines.filter { !$0.mine || $0.sendID != nil || ($0.run.map(started.contains) ?? true) } }
        if let answering { lines = lines.last { !$0.mine && $0.answers == answering }.map { [$0] } ?? [] }
        return lines.compactMap { row in
            var row = row
            switch style {
            case .verbatim: break
            case .log:
                var lines = row.text.split(separator: "\n", omittingEmptySubsequences: false)[...]
                while let first = lines.first?.trimmingCharacters(in: .whitespaces),
                      first.isEmpty || (first.hasPrefix("[") && first.hasSuffix("]")) { lines = lines.dropFirst() }
                row.text = lines.joined(separator: "\n")
                if row.text.hasPrefix("[from: "), let end = row.text.range(of: "]") { row.text = String(row.text[end.upperBound...]) }
                row.text = row.text.trimmingCharacters(in: .whitespaces)
            case .thread:
                if !row.mine {
                    row.text = bridgedText(row.text)
                    if owner != nil, let note = row.text.range(of: "(Dot sees your answer only if", options: .backwards) {
                        row.text = row.text[..<note.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                }
            }
            if (style == .log || owner != nil) && row.text.isEmpty {
                guard row.mine, row.sendID != nil, case .array(let files)? = row.metadata["attachments"], !files.isEmpty else { return nil }
            }
            let source = row.source ?? [unattested, JSONValue.objectOrEmpty(row.metadata["origin"])["agent"]?.stringValue,
                JSONValue.objectOrEmpty(row.metadata["envelope"])["agent"]?.stringValue].compactMap { $0 }
                .first { !["", "self", "agent", "peer", "another agent"].contains($0) }
            let name = source.map { (names[$0] ?? ($0.hasPrefix("peer:") ? unlistedPeer : nil) ?? $0)
                + (row.source == nil ? " (unattested)" : "") } ?? "another agent"
            row.speaker = row.byPerson ? person : row.mine ? own : row.contact ? contactPrefix + name : person
            return row
        }
    }

    public static func bridgedText(_ content: String) -> String {
        var rows = BridgeRoutingPrefix.stripping(content).split(separator: "\n", omittingEmptySubsequences: false)[...]
        while let first = rows.first?.trimmingCharacters(in: .whitespaces),
              first.isEmpty || (first.hasPrefix("[") && first.hasSuffix("]")) || (first.hasPrefix("{\"agent\"") && first.hasSuffix("}")) {
            rows = rows.dropFirst()
        }
        return rows.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
