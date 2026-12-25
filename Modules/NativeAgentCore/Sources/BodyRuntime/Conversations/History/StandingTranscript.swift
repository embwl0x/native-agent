import Darwin
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import Synchronization
// Blueprint: | `StandingTranscript.swift` | `StandingTranscript`: the one reader of a conversation's file: its saved rows as they are now, each with the notes written over it since laid on it (`TranscriptLay`), session-bound, with the damage among them (every reading keeps each row that reads, and counts and places the lines that do not). It stands for the whole file or for the end of it from one line on, and takes in more both ways: what was added since (`next`) and what came before (`end`). Only the lines a reading takes in are read, and only a row a new note lies on is another row. Rows are laid for the turn that replays them, as they are decoded or, when they already stood, all at once, and what its moments come to in other rooms (`SessionStrand.Told`) is held beside them |

final class StandingTranscript: Sendable {
    typealias Taking = @Sendable (HistoryChatMessage, JSONValue) throws -> Void

    struct Fault: Sendable {
        enum Kind: Sendable { case unreadable, empty, blank, malformed, loose, misshapen }
        let kind: Kind
        let digest: String

        init(_ kind: Kind, _ bytes: Data) {
            self.kind = kind
            digest = SHA256Hex.of(bytes)
        }
    }

    struct Line: Sendable {
        let start: Int
        let end: Int
        let noted: Int
        let closed: Bool
        let row: HistoryChatMessage?
        let fault: Fault?

        var message: HistoryChatMessage? { row.flatMap { $0.row.isMessage ? $0 : nil } }
        var awaiting: Bool { row?.facts["awaitingConsumption"] == .bool(true) }
        var isUnread: Bool {
            switch fault?.kind {
            case nil, .empty, .blank: false
            case .unreadable, .malformed, .loose, .misshapen: true
            }
        }
        var savedID: String? { row?.savedMessageID }
    }

    private struct Entry: Sendable {
        let place: TranscriptFile.Place
        let end: Int
        let closed: Bool
        let lay: TranscriptLay.Line
        var isShown = true
        var row: HistoryChatMessage?
        var fault: Fault?
        var noted: [Int] = []
    }

    static let opening: Taking = { message, value in DecodedRows.keep(value, as: message.mark) }

    let session: String
    let stamp: SnapshotTailOpLog.FileStamp
    let bytes: Int
    let lines: [Line]
    let brought: (lines: Int, bytes: Int)
    let replay: SessionHistoryReadResult
    let file: TranscriptFile
    private let from: Int
    private let entries: [Entry]
    private let heldRows: Int
    private let laid: Atomic<Bool>
    private let settling: Mutex<(moments: [SettledMoment], isNow: Bool)?>
    private let positioning = Mutex<PhonePositions?>(nil)
    let telling: Mutex<(told: SessionStrand.Told, isNow: Bool)?>

    var moments: [SettledMoment] {
        get throws {
            let held = settling.withLock { $0 }
            if let held, held.isNow { return held.moments }
            let read = try SettledMoment.all(in: replay.messages, after: held?.moments ?? [])
            settling.withLock { $0 = (moments: read, isNow: true) }
            return read
        }
    }

    private var lastTold: SessionStrand.Told? { telling.withLock { $0?.told } }

    var positions: PhonePositions {
        if let positions = positioning.withLock({ $0 }) { return positions }
        let read = PhonePositions(lines, of: session)
        positioning.withLock { $0 = read }
        return read
    }

    var isWhole: Bool { from == 0 }
    var written: Int { lines.count { $0.row != nil || $0.isUnread } }
    var heldBytes: Int { heldRows + TranscriptFile.heldBytes + file.laidBytes }

    var isLaid: Bool { laid.load(ordering: .acquiring) }

    func lay() throws {
        guard !isLaid else { return }
        _ = try lines.compactMap(\.message).inParallel { try SessionHistoryPromptRenderer.lay($0, from: $0.passing()) }
        laid.store(true, ordering: .releasing)
    }

    func isNow(at url: URL) -> Bool { !file.isOver && stamp == SnapshotTailOpLog.fileStamp(url) }

    func reaches(_ newest: Int) -> Bool { from <= max(0, bytes - newest) }

    func newest(_ count: Int) -> ArraySlice<Line> { lines.drop { $0.start < bytes - count } }

    func evidence(bytesRead: Int) -> SessionHistoryReadResult {
        Self.result(lines[...], isAll: isWhole, mode: isWhole ? "full" : "tail", bytes: bytes, bytesRead: bytesRead, replaying: false) { $0 }
    }

    private init(_ session: String, _ kept: [Entry], adding fresh: [Entry], before: Bool = false, from: Int, at now: Opened, broughtBytes: Int,
                 laying: Bool = false, taking: Taking? = nil, after held: StandingTranscript? = nil) throws {
        let entries = try Self.noted(before ? fresh + kept : kept + fresh, isWhole: from == 0, in: session, of: now.file, laying: laying, taking: taking)
        let lines = entries.lines
        self.session = session
        self.entries = entries.all
        self.lines = lines
        self.from = from
        (file, stamp, bytes) = now
        laid = Atomic(laying && held?.isLaid != false)
        let moments = before ? [] : held?.settling.withLock { $0?.moments } ?? []
        settling = Mutex(moments.isEmpty ? nil : (moments: moments, isNow: false))
        telling = Mutex((before ? nil : held?.lastTold).map { (told: $0.holding(moments), isNow: false) })
        heldRows = entries.all.reduce(0) { $0 + MemoryLayout<Entry>.stride + MemoryLayout<Line>.stride + 512 + ($1.row?.row.heldBytes ?? 0) }
        brought = before ? (lines: fresh.count + (held?.brought.lines ?? 0), bytes: broughtBytes + (held?.brought.bytes ?? 0))
            : (lines: fresh.count, bytes: broughtBytes)
        replay = StandingTranscript.result(lines[...], mode: "replay_full", bytes: now.size, bytesRead: 0, replaying: true) { rows in
            var seen: Set<String> = []
            return rows.filter { $0.savedMessageID.map { seen.insert($0).inserted } ?? false }
        }
    }

    static func next(after held: StandingTranscript?, of session: String, at url: URL, laying: Bool = false, taking: Taking? = nil) throws -> StandingTranscript? {
        guard let now = try open(url) else { return nil }
        let next = try reading(now, after: held.flatMap { $0.stands(in: now) ? $0 : nil }, of: session, laying: laying, taking: taking)
        if laying { try next.lay() }
        return next
    }

    static func end(after held: StandingTranscript?, of session: String, at url: URL, newest count: Int, taking: Taking? = nil,
                    enough: (StandingTranscript) -> Bool) throws -> StandingTranscript? {
        guard let now = try open(url) else { return nil }
        var end = if let held, held.stands(in: now) { try reading(now, after: held, of: session, taking: taking) }
            else { try StandingTranscript(session, [], adding: [], from: now.size, at: now, broughtBytes: 0) }
        var reach = count
        while !end.isWhole, !end.reaches(reach) || !enough(end) {
            if end.reaches(reach) { reach = max(64 * 1024, (end.bytes - end.from) * 2) }
            end = try end.back(to: max(0, end.bytes - reach), taking: taking)
        }
        return end
    }

    private static func reading(_ now: Opened, after held: StandingTranscript?, of session: String, laying: Bool = false,
                                taking: Taking?) throws -> StandingTranscript {
        let kept = held?.entries.filter(\.closed) ?? [], start = kept.last?.end ?? held?.from ?? 0
        let data = now.size > start ? try now.file.bytes(in: start..<now.size) : Data()
        let fresh = try rows(in: data, from: start).inParallel { try decoded($0, in: session, of: now.file, laying: laying, taking: taking) }
        return try StandingTranscript(session, kept, adding: fresh, from: held?.from ?? 0, at: now, broughtBytes: data.count,
                                      laying: laying, taking: taking, after: held)
    }

    private func back(to boundary: Int, taking: Taking?) throws -> StandingTranscript {
        let (start, data) = try Self.earlier(in: file, before: from, to: boundary)
        let fresh = try Self.rows(in: data, from: start).inParallel { [session, file] in try Self.decoded($0, in: session, of: file, taking: taking) }
        return try StandingTranscript(session, entries, adding: fresh, before: true, from: start, at: (file, stamp, bytes),
                                      broughtBytes: data.count, taking: taking, after: self)
    }

    private func stands(in now: Opened) -> Bool {
        guard !file.isOver, now.file === file, now.size > bytes || now.stamp == stamp else { return false }
        return entries.last(where: \.closed).map { file.held($0.place) != nil } ?? isWhole
    }

    func written(_ line: Line) throws -> Data {
        if let row = try line.row?.row.written() { return row }
        let bytes = try file.bytes(in: line.start..<line.end)
        return Data(ContactThread.transcriptRowBytes(line.closed ? bytes.dropLast() : bytes[...], terminated: line.closed))
    }

    func admitted() -> (boundary: String, withheld: [String])? {
        guard let boundary = replay.messages.last?.savedMessageID else { return nil }
        let before = lines.prefix { $0.savedID != boundary }
        return (boundary, before.compactMap { $0.awaiting ? $0.savedID : nil })
    }

    static func messages(in transcript: StandingTranscript?, through boundary: String, withholding withheld: [String]) throws -> SessionHistoryReadResult {
        guard let transcript else {
            throw SessionTranscriptError(errorDescription: "Its transcript is missing.")
        }
        guard let end = transcript.lines.firstIndex(where: { $0.savedID == boundary }) else {
            throw SessionTranscriptError(errorDescription: "It no longer holds the message \(boundary) the line was born at.")
        }
        var seen = Set(withheld)
        return result(transcript.lines[...end], isAll: end + 1 == transcript.lines.count, mode: "admitted_prefix", bytes: transcript.bytes,
                      bytesRead: 0, replaying: true) { rows in rows.filter { $0.savedMessageID.map { seen.insert($0).inserted } ?? false } }
    }

    typealias Opened = (file: TranscriptFile, stamp: SnapshotTailOpLog.FileStamp, size: Int)

    private static func open(_ url: URL) throws -> Opened? {
        let handle: FileHandle
        do { handle = try DurableFiles.openRegularFeed(url.resolvingSymlinksInPath()) }
        catch let error as CocoaError where error.isFileAbsent { return nil }
        defer { try? handle.close() }
        var info = stat()
        guard unsafe fstat(handle.fileDescriptor, &info) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        guard let size = Int(exactly: info.st_size), size >= 0 else { throw CocoaError(.fileReadTooLarge) }
        return (try TranscriptFile.of(handle, info), SnapshotTailOpLog.FileStamp(info), size)
    }

    private static func earlier(in file: TranscriptFile, before end: Int, to boundary: Int) throws -> (start: Int, data: Data) {
        var chunks: [Data] = [], start = end
        reading: while start > 0 {
            try Task.checkCancellation()
            let offset = max(0, start > boundary ? boundary : start - 64 * 1024), chunk = try file.bytes(in: offset..<start)
            start = offset
            if offset > 0, offset <= boundary {
                for index in chunk.indices.reversed() where chunk[index] == ContactThread.transcriptLineFeed && offset + index + 1 <= boundary {
                    chunks.append(chunk[(index + 1)...])
                    start = offset + index + 1
                    break reading
                }
            }
            chunks.append(chunk)
        }
        return (start, chunks.reversed().reduce(into: Data(capacity: end - start)) { $0.append($1) })
    }

    private typealias Row = (bytes: Data, start: Int, end: Int, closed: Bool)

    private static func rows(in data: Data, from start: Int) -> [Row] {
        var rows: [Row] = []
        ContactThread.visitPhysicalRows(in: data) { row, end, closed in
            rows.append((row, start + row.startIndex - data.startIndex, start + end - data.startIndex, closed))
        }
        return rows
    }

    private static func decoded(_ row: Row, in session: String, of file: TranscriptFile, laying: Bool = false, taking: Taking? = nil) throws -> Entry {
        let place = TranscriptFile.Place(row.bytes, at: row.start..<row.start + row.bytes.count)
        func entry(_ fault: Fault.Kind) -> Entry {
            Entry(place: place, end: row.end, closed: row.closed, lay: .init(row: nil), fault: Fault(fault, row.bytes))
        }
        guard !row.bytes.isEmpty else { return entry(.empty) }
        do { _ = try UTF8Span(validating: row.bytes.span) } catch {
            return entry(!row.closed && ContactThread.isCut(row.bytes) ? .malformed : .unreadable)
        }
        return try autoreleasepool {
            let value: JSONValue
            do { value = try SavedRow.value(in: row.bytes) } catch {
                let words = String(decoding: row.bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                return entry(words.isEmpty ? .blank : .malformed)
            }
            guard case .object(let fields) = value else { return entry(.loose) }
            guard let note = TranscriptNote(fields) else {
                let message = try Self.message(fields, value, of: file, [place], isLine: true, print: place.print, in: session, laying: laying, taking: taking) { row.bytes }
                return Entry(place: place, end: row.end, closed: row.closed, lay: .init(row: message.row.identity), row: message,
                             fault: message.row.isMessage ? nil : Fault(.misshapen, row.bytes))
            }
            let isShown = note.gone || note.row != nil || note.patch.contains { key, value in
                key != "metadata" || value.objectValue?.keys.contains { $0 != SentTurnContext.metadataKey } ?? true
            }
            let message = try note.row.map { fields in
                try Self.message(fields, .object(fields), of: file, [place], isLine: false, print: place.print, in: session, laying: laying, taking: taking) {
                    try JSONValue.object(fields).serializedData(pretty: false)
                }
            }
            return Entry(place: place, end: row.end, closed: row.closed, lay: .init(note), isShown: isShown, row: message,
                         fault: message?.row.isMessage == false ? Fault(.misshapen, row.bytes) : nil)
        }
    }

    private static func message(_ fields: [String: JSONValue], _ value: JSONValue, of file: TranscriptFile, _ places: [TranscriptFile.Place], isLine: Bool,
                                print: UInt64, in session: String, laying: Bool, taking: Taking?, bytes: () throws -> Data) throws -> HistoryChatMessage {
        let message = HistoryChatMessage(SavedRow(fields, in: session, from: .file(file, places, isLine: isLine), print: print))
        guard message.row.isMessage else { return message }
        if laying {
            try SessionHistoryPromptRenderer.lay(message, from: message.row.bound(value))
            if message.role != "tool" { message.row.carryHash(of: try bytes()) }
        }
        try taking?(message, value)
        return message
    }

    private static func noted(_ entries: [Entry], isWhole: Bool, in session: String, of file: TranscriptFile, laying: Bool,
                              taking: Taking?) throws -> (all: [Entry], lines: [Line]) {
        let rows = TranscriptLay.rows(entries.map(\.lay), whole: isWhole)
        var all = entries
        let owed = rows.filter { row in entries[row.line].row != nil && entries[row.line].noted != row.notes.map { entries[$0].place.range.lowerBound } }
        for (at, entry) in try owed.inParallel({ row in (row.line, try Self.noted(entries[row.line], by: row.notes.map { entries[$0] }, in: session, of: file,
                                                                              laying: laying, taking: taking)) }) { all[at] = entry }
        return (all, rows.map { row in
            let entry = all[row.line]
            return Line(start: entries[row.under].place.range.lowerBound, end: entry.end, noted: row.notes.last.map { entries[$0].end } ?? 0,
                        closed: entry.closed, row: entry.row, fault: entry.fault)
        })
    }

    private static func noted(_ entry: Entry, by notes: [Entry], in session: String, of file: TranscriptFile, laying: Bool, taking: Taking?) throws -> Entry {
        try autoreleasepool {
            let places = [entry.place] + notes.map(\.place), fields = try SavedRow.noted(file.open(places))
            let print = notes.reduce(entry.place.print) { $1.isShown ? $0 &* 31 &+ $1.place.print : $0 }
            let message = try Self.message(fields, .object(fields), of: file, places, isLine: false, print: print, in: session, laying: laying, taking: taking) {
                try JSONValue.object(fields).serializedData(pretty: false)
            }
            var entry = entry
            entry.row = message
            entry.fault = message.row.isMessage ? nil : try Fault(.misshapen, JSONValue.object(fields).serializedData(pretty: false))
            entry.noted = notes.map { $0.place.range.lowerBound }
            return entry
        }
    }

    private static func result(_ lines: ArraySlice<Line>, isAll: Bool = true, mode: String, bytes: Int, bytesRead: Int,
                               replaying: Bool, returning: ([HistoryChatMessage]) -> [HistoryChatMessage]) -> SessionHistoryReadResult {
        var malformed = 0, misshapen = 0, evidence: [String] = [], read: [HistoryChatMessage] = [], beforeUnread: Int?
        read.reserveCapacity(lines.count)
        for (index, line) in zip(lines.indices, lines) where !(replaying && line.awaiting) {
            if let message = line.message, !replaying || !message.row.line.isWorkCopy { read.append(message) }
            guard line.isUnread, let fault = line.fault else { continue }
            if fault.kind == .misshapen { misshapen += 1 } else { malformed += 1 }
            beforeUnread = read.count
            if evidence.count < 8 { evidence.append("selected row \(index + 1) sha256 \(fault.digest)") }
        }
        let messages = returning(read)
        return .init(messages: messages, stats: .init(
            mode: mode, sourceBytes: Int64(bytes), bytesRead: Int64(bytesRead), linesRead: lines.count,
            decodedCount: read.count, malformedRowCount: malformed, invalidShapeRowCount: misshapen, damageEvidence: evidence,
            rowsSinceUnread: beforeUnread.map { read.count - $0 },
            returnedCount: messages.count, truncated: !isAll || read.count != messages.count))
    }
}
