import Foundation
import NativeAgentShared
import Darwin
import Synchronization
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ContactThread.swift` | Locked transcript storage, the one place a conversation's file is added to, each time from a last row that is whole, its rows as their notes leave them for readers below `StandingTranscript`, and shared physical row boundaries |

public enum ContactThread {

    public static func decodeRow(_ data: Data) throws -> [String: JSONValue] {
        do {
            guard case .object(let fields) = try JSONValue.parseUTF8(data.bytes) else { throw CocoaError(.fileReadCorruptFile) }
            return fields
        } catch where data.contains(0) {
            throw CocoaError(.fileReadCorruptFile)
        }
    }

    package static func identity(in row: [String: JSONValue]) -> String? {
        row["id"]?.stringValue ?? row["message_id"]?.stringValue
    }

    private struct RunIndex {
        var stamp: SnapshotTailOpLog.FileStamp
        var ids: Set<String>
    }

    private static let runIndices = Mutex<[String: RunIndex]>([:])

    @discardableResult
    package static func append(_ row: JSONValue, to path: URL, uniqueRunID: String? = nil) async throws -> DurableFiles.AppendRevision? {
        try await append([row], to: path, uniqueRunID: uniqueRunID)
    }

    @discardableResult
    package static func append(_ lines: [JSONValue], to path: URL,
                               uniqueRunID: String? = nil) async throws -> DurableFiles.AppendRevision? {
        try await DurableFiles.withFileLock(path) { () async throws -> DurableFiles.AppendRevision? in
            let key = path.standardizedFileURL.path
            var index = runIndices.withLock { $0.removeValue(forKey: key) }
            if let cached = index {
                let duplicate = uniqueRunID.map(cached.ids.contains) == true
                if cached.stamp != SnapshotTailOpLog.fileStamp(path) {
                    index = nil
                } else if duplicate {
                    runIndices.withLock { $0[key] = cached }
                    return nil
                }
            }
            if let uniqueRunID, index == nil {
                let read = try savedRows(at: path) { ["id": $0["id"] ?? .null, "runId": $0["runId"] ?? .null] }
                guard read.stamp == SnapshotTailOpLog.fileStamp(path) else {
                    throw PersistenceCoreError.ioFailure("Transcript changed while reading \(path.path)")
                }
                let ids = Set(read.rows.compactMap { $0["runId"]?.stringValue })
                index = RunIndex(stamp: read.stamp, ids: ids)
                if ids.contains(uniqueRunID) {
                    runIndices.withLock { $0[key] = index }
                    return nil
                }
            }
            if let cut = try cutTornRow(at: path) { index?.stamp = cut }
            let written = try DurableFiles.appendRecords(lines, to: path, durable: true, trackingRevision: true)
            if let written, let stamp = index?.stamp, written.extended(stamp) {
                let rows = lines.compactMap(\.objectValue)
                index?.ids.formUnion(rows.compactMap { (TranscriptNote($0)?.row ?? $0)["runId"]?.stringValue })
                index?.stamp = written.after
                if !rows.contains(where: { TranscriptNote($0)?.gone == true }) { runIndices.withLock { $0[key] = index } }
            }
            return written
        }
    }

    package static func isCut(_ row: Data) -> Bool {
        do { _ = try UTF8Span(validating: row.span) } catch {
            return error.kind == .truncatedScalar && error.byteOffsets.upperBound == row.count
        }
        let words = Data(String(decoding: row, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        return (try? JSONValue.parseUTF8(words.bytes)) == nil
    }

    static func closed(_ bytes: Data) -> Data {
        guard let last = bytes.last, last != transcriptLineFeed else { return bytes }
        let row = bytes.lastIndex(of: transcriptLineFeed).map { $0 + 1 } ?? bytes.startIndex
        return isCut(bytes[row...]) ? Data(bytes[..<row]) : bytes + [transcriptLineFeed]
    }

    private static func cutTornRow(at path: URL) throws -> SnapshotTailOpLog.FileStamp? {
        let handle: FileHandle, info: stat
        do { (handle, info) = try openLog(at: path) }
        catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) { return nil }
        defer { _ = close(handle.fileDescriptor) }
        guard info.st_size > 0, try read(handle, from: UInt64(info.st_size - 1), bytes: 1)?.first != transcriptLineFeed,
              let row = try DurableFiles.tailPhysicalLines(path, limit: 1, maxBytes: nil)?.lines.last, isCut(row) else { return nil }
        return try DurableFiles.cut(path, to: Int(info.st_size) - row.count, from: SnapshotTailOpLog.FileStamp(info))
    }

    package static func savedRows(
        at path: URL, holding: ([String: JSONValue]) -> [String: JSONValue]? = { $0 }
    ) throws -> (rows: [[String: JSONValue]], report: JSONLReadReport, stamp: SnapshotTailOpLog.FileStamp) {
        var lines: [TranscriptLay.Line] = [], held: [Int: [String: JSONValue]] = [:], patches: [Int: [String: JSONValue]] = [:]
        let read = try visitRows(at: path) { bytes in
            let fields = try decodeRow(bytes)
            if let note = TranscriptNote(fields) {
                held[lines.count] = note.row.flatMap(holding)
                patches[lines.count] = note.patch
                lines.append(.init(note))
            } else {
                held[lines.count] = holding(fields)
                lines.append(.init(row: identity(in: fields)))
            }
        }
        let rows = TranscriptLay.rows(lines).compactMap { row in
            held[row.line].map { row.notes.reduce($0) { TranscriptNote.laid(patches[$1] ?? [:], over: $0) } }
        }
        return (rows, read.report, read.stamp)
    }

    @concurrent package static func upsertApprovalReceipt(
        at path: URL, approvalID: String, recoveredAt: String?,
        makeRow: @Sendable ([String: JSONValue]?) throws -> JSONValue
    ) async throws {
        try await DurableFiles.withFileLock(path) {
            let recovered = recoveredAt.flatMap(NativeTimestampFormat.parseISO8601FractionalFirst)
            let isReceipt: ([String: JSONValue]) -> Bool = { $0["metadata"]?.objectValue?["approvalId"] == .string(approvalID) }
            let rows = try savedRows(at: path) { row in
                isReceipt(row) ? row : row.filter { ["id", "message_id", "createdAt"].contains($0.key) }
            }.rows
            let existing = rows.first(where: isReceipt), row = try makeRow(existing)
            guard case .object(let fields) = row else { throw CocoaError(.coderInvalidValue) }
            if let existing {
                guard let id = identity(in: existing) else { throw CocoaError(.fileReadCorruptFile) }
                let patch = TranscriptNote.patch(from: existing, to: fields)
                if !patch.isEmpty { try await append(TranscriptNote(over: id, patch: patch).line, to: path) }
                return
            }
            let newer = recovered.flatMap { recovered in
                rows.firstIndex { row in
                    row["createdAt"]?.stringValue.flatMap(NativeTimestampFormat.parseISO8601FractionalFirst).map { $0 > recovered } ?? false
                }
            }
            guard let newer else {
                try await append(row, to: path)
                return
            }
            try await append(TranscriptNote(fields, after: rows[..<newer].compactMap(identity).last ?? "").line, to: path)
        }
    }

    public struct Line: Sendable, Equatable {
        public var id: String
        public var role: String
        private enum Words: Sendable, Equatable {
            case saved(String)
            case spoken(ReplyText)
        }
        private var words: Words
        public var text: String {
            get {
                switch words {
                case .saved(let content): content
                case .spoken(let body): body.value
                }
            }
            set { words = .spoken(ReplyText(newValue)) }
        }
        package var speech: ReplyText {
            get {
                switch words {
                case .spoken(let body): return body
                case .saved(let content):
                    if role == "user", provenanceFailure == nil, let reply = FramedReply.read(content, metadata: metadata) { return reply }
                    return ReplyText(content)
                }
            }
            set { words = .spoken(newValue) }
        }
        public var timestamp: String?
        public var date: Date?
        public var place: Date?
        public var at: Date { date ?? place ?? .distantPast }
        public var run: String?
        public let stamp: TranscriptRowStamp
        public var byPerson: Bool
        public var door: String?
        public var fetched = false
        public var answers: String?
        public var sendID: String?
        public var sendState: String?
        public var metadata: [String: JSONValue] = [:]
        public var session: String?
        public var views: [ShownView] = []
        public var speaker = ""
        public private(set) var provenanceFailure: String?
        public var mine: Bool { role == "assistant" || stamp.source == "self" }
        public var contact: Bool { stamp.contact && !mine }
        public var source: String? { contact ? stamp.source : nil }
        public var steeredBy: [String] { stamp.steeredBy }
        public var speakers: [String] { contact ? [source ?? "another agent"] : [] }
        public var human: Bool {
            !isWorkCopy && provenanceFailure == nil && role == "user" && metadata["mechanicalKind"] == nil && !mine && !contact
                && JSONValue.objectOrEmpty(metadata["origin"])["authored"] != .string("agent")
        }

        public init(text: String, stamp: TranscriptRowStamp, id: String = "", role: String = "user") {
            self.id = id; self.role = role; self.words = .spoken(ReplyText(text)); self.stamp = stamp
            self.byPerson = false
        }

        public init(_ row: [String: JSONValue], role: String? = nil, text: String? = nil, timestamp: String? = nil, metadata: [String: JSONValue]? = nil) {
            let role = role ?? row["role"]?.stringValue ?? ""
            let metadata = metadata ?? JSONValue.objectOrEmpty(row["metadata"])
            let id = row["id"]?.stringValue ?? ""
            let failure = Self.provenanceFailure(in: row, metadata: metadata)
            let content = text ?? row["content"]?.stringValue ?? ""
            self.init(text: content,
                      stamp: failure != nil ? .init(source: nil, steeredBy: [], contact: false) : row["stamp"] == nil
                        ? .of(id: id, role: role, metadata: metadata, rowSource: row["source"]?.stringValue)
                        : (TranscriptRowStamp(json: row["stamp"]) ?? .init(source: nil, steeredBy: [], contact: false)), id: id, role: role)
            self.words = .saved(content)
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

        private static let askedPrefix = "asked-"

        package static func original(_ id: String?) -> String? {
            guard let id, id.hasPrefix(askedPrefix) else { return nil }
            return String(id.dropFirst(askedPrefix.count))
        }

        package var isWorkCopy: Bool { Self.original(id) != nil }

        package static func provenanceFailure(in row: [String: JSONValue], metadata: [String: JSONValue]) -> String? {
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

    package static func visitPhysicalRows(in data: Data, _ visit: (Data, Data.Index, Bool) -> Void) {
        let tail = visitTerminatedRows(in: data) { visit($0, $1, true) }
        if tail < data.endIndex { visit(data[tail...], data.endIndex, false) }
    }

    private static func visitTerminatedRows(in data: Data, _ visit: (Data, Data.Index) -> Void) -> Data.Index {
        let count = data.count
        var cursor = data.startIndex
        unsafe data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress, count > 0 else { return }
            var search = 0
            while search < count,
                  let found = unsafe memchr(base.advanced(by: search), CInt(transcriptLineFeed), count - search) {
                let newline = unsafe base.distance(to: UnsafeRawPointer(found))
                let end = data.startIndex + newline
                let row = transcriptRowBytes(data[cursor..<end], terminated: true)
                cursor = end + 1
                visit(row, cursor)
                search = newline + 1
            }
        }
        return cursor
    }

    package static func visitBatches(in range: Range<Int>, read: (Range<Int>) throws -> Data,
                                     _ visit: (Data, Int) throws -> Void) throws {
        var pending = Data(), offset = range.lowerBound
        let newline = Data([transcriptLineFeed])
        while offset < range.upperBound {
            let start = offset - pending.count
            let end = offset + min(1 << 20, range.upperBound - offset)
            let chunk = try read(offset..<end)
            guard !chunk.isEmpty else { throw CocoaError(.fileReadUnknown) }
            offset += chunk.count
            let through = offset == range.upperBound ? chunk.endIndex
                : chunk.range(of: newline, options: .backwards)?.upperBound ?? chunk.startIndex
            if pending.isEmpty {
                if through > chunk.startIndex { try visit(chunk[..<through], start) }
            } else {
                pending.append(chunk[..<through])
                if through > chunk.startIndex {
                    try visit(pending, start)
                    pending = Data()
                }
            }
            pending.append(chunk[through...])
        }
    }

    @discardableResult
    static func visitBatches(at path: URL, _ visit: (Data) throws -> Void) throws -> SnapshotTailOpLog.FileStamp? {
        let handle: FileHandle, info: stat
        do { (handle, info) = try openLog(at: path) }
        catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) { return nil }
        defer { _ = close(handle.fileDescriptor) }
        guard let size = Int(exactly: info.st_size) else { throw CocoaError(.fileReadTooLarge) }
        try visitBatches(in: 0..<size, read: { try handle.read(upToCount: $0.count) ?? Data() }) { bytes, _ in
            try autoreleasepool { try visit(bytes) }
        }
        return SnapshotTailOpLog.FileStamp(info)
    }

    private static func visitRows(at path: URL, _ visit: (Data) throws -> Void) throws
        -> (report: JSONLReadReport, stamp: SnapshotTailOpLog.FileStamp) {
        var report = JSONLReadReport()
        func take(_ row: Data, closed: Bool) {
            report.physicalLineCount += 1
            if !closed, isCut(row) { report.trailingPartialLine = true; return }
            do {
                _ = try UTF8Span(validating: row.span)
                try visit(row)
            } catch { report.malformedLineCount += 1 }
        }
        let stamp = try visitBatches(at: path) { batch in
            visitPhysicalRows(in: batch) { row, _, closed in take(row, closed: closed) }
        }
        return (report, stamp ?? .absent)
    }

    private static func openLog(at path: URL) throws -> (FileHandle, stat) {
        let fd = unsafe open(path.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        do {
            var info = stat()
            guard unsafe fstat(fd, &info) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
            guard (info.st_mode & S_IFMT) == S_IFREG, info.st_size >= 0 else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return (FileHandle(fileDescriptor: fd, closeOnDealloc: false), info)
        } catch {
            _ = close(fd)
            throw error
        }
    }

    package static func regularFileRevision(at path: URL) -> SnapshotTailOpLog.FileStamp? {
        var info = stat()
        guard unsafe lstat(path.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        return SnapshotTailOpLog.FileStamp(info)
    }

    public static func project(_ rows: some Sequence<Line>, style: TextStyle = .verbatim, thread owner: String? = nil,
                               person: String = "the user", own: String = "you", names: [String: String] = [:],
                               contactPrefix: String = "", unattested: String? = nil,
                               answering: String? = nil) -> [Line] {
        var started: Set<String> = [], seen: Set<String> = []
        var lines = rows.filter { row in
            guard row.provenanceFailure == nil, !row.isWorkCopy else { return false }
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
            case .log, .thread: row.text = row.speech.value
            }
            if (style == .log || owner != nil) && row.text.isEmpty {
                guard row.mine, row.sendID != nil, case .array(let files)? = row.metadata["attachments"], !files.isEmpty else { return nil }
            }
            let source = row.source ?? [unattested, JSONValue.objectOrEmpty(row.metadata["origin"])["agent"]?.stringValue,
                JSONValue.objectOrEmpty(row.metadata["envelope"])["agent"]?.stringValue].compactMap { $0 }
                .first { !["", "self", "agent", "peer", "another agent"].contains($0) }
            let name = source.map { (names[$0] ?? $0)
                + (row.source == nil ? " (unattested)" : "") } ?? "another agent"
            row.speaker = row.byPerson ? person : row.mine ? own : row.contact ? contactPrefix + name : person
            return row
        }
    }
}
