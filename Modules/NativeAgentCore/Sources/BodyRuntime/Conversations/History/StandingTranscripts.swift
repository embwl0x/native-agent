import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `StandingTranscripts.swift` | `StandingTranscripts`: the conversations standing now, each by its session and file, and the ends of those not standing whole; the saved rows a writer reads under its lock, and the notes it writes over them: a late change is a note on the row it changes and nothing saved is written over; and the one call that lets a conversation go: its rows and its laid history |

enum StandingTranscripts {
    struct Reading: Sendable {
        let value: StandingTranscript?
        let brought: (rows: Int, bytes: Int)?
        let tally: Tally

        init(_ value: StandingTranscript?, brought: Bool) {
            self.value = value
            self.brought = brought ? (rows: value?.brought.lines ?? 0, bytes: value?.brought.bytes ?? 0) : nil
            tally = Tally(value, brought: self.brought ?? (rows: 0, bytes: 0))
        }
    }

    struct Tally: Sendable {
        let stood: Int
        private let brought: (rows: Int, bytes: Int)
        private let opened: TranscriptFile.Openings?
        private let before: (rows: Int, bytes: Int)

        fileprivate init(_ value: StandingTranscript?, brought: (rows: Int, bytes: Int)) {
            stood = (value?.lines.count ?? 0) - brought.rows
            self.brought = brought
            opened = value?.file.opened
            before = opened?.now ?? (rows: 0, bytes: 0)
        }

        var read: (rows: Int, bytes: Int) {
            let now = opened?.now ?? (rows: 0, bytes: 0)
            return (rows: brought.rows + now.rows - before.rows, bytes: brought.bytes + now.bytes - before.bytes)
        }
    }

    struct Saved: Sendable {
        let transcript: StandingTranscript?
        let rows: [HistoryChatMessage]
        let stamp: SnapshotTailOpLog.FileStamp
        private let url: URL

        fileprivate init(_ transcript: StandingTranscript?, at url: URL) {
            self.transcript = transcript
            self.url = url
            rows = transcript?.lines.compactMap(\.row) ?? []
            stamp = transcript?.stamp ?? .absent
        }

        var cardMayBeUnread: (any Error)? {
            transcript?.replay.missing.map { _ in
                PersistenceCoreError.ioFailure("Part of what was saved in this conversation can’t be read, and this request may be in it. Nothing was changed.")
            }
        }

        func note(over row: HistoryChatMessage, _ edit: (inout [String: JSONValue]) throws -> Void) async throws {
            var now = try row.opened()
            try edit(&now)
            try await note([(over: row, now: now)])
        }

        func note(_ changes: [(over: HistoryChatMessage, now: [String: JSONValue])], adding row: JSONValue? = nil) async throws {
            let notes = try changes.compactMap { row, now -> JSONValue? in
                let patch = TranscriptNote.patch(from: try row.opened(), to: now)
                return patch.isEmpty ? nil : TranscriptNote(over: try id(row), patch: patch).line
            }
            let lines = [row].compactMap { $0 } + notes
            if !lines.isEmpty { try await ContactThread.append(lines, to: url) }
        }

        func add(_ row: [String: JSONValue], insteadOf old: HistoryChatMessage, after place: HistoryChatMessage? = nil) async throws {
            try await ContactThread.append(TranscriptNote(row, after: try place.map(id), insteadOf: id(old)).line, to: url)
        }

        private func id(_ row: HistoryChatMessage) throws -> String {
            guard let id = row.row.identity else { throw CocoaError(.fileWriteUnknown) }
            return id
        }
    }

    private static let standing = Standing<StandingTranscript>(maximumWeight: 128 * 1024 * 1024) { $0.heldBytes }
    private static let ends = Standing<StandingTranscript>(maximumWeight: 32 * 1024 * 1024) { $0.heldBytes }

    static func weigh() {
        standing.weigh()
        ends.weigh()
    }

    static func rest(sparing sessions: Set<String>) -> Int {
        let inHand: (String) -> Bool = { sessions.contains(String($0.prefix { $0 != "\u{1F}" })) }
        return standing.rest(sparing: inHand) + ends.rest(sparing: inHand)
    }

    static func now(_ session: String, at url: URL, keeping: Bool = true, laying: Bool = false, taking: StandingTranscript.Taking? = nil) async throws -> Reading {
        let key = Self.key(session, url)
        let read = try await standing.now(key, keeping: keeping, isNow: { $0.isNow(at: url) && (!laying || $0.isLaid) },
                                          next: { held, _ in try StandingTranscript.next(after: held, of: session, at: url, laying: laying, taking: taking) })
        if standing.held(key) != nil { ends.letGo(key) }
        return Reading(read.value, brought: read.brought)
    }

    static func whole(_ session: String, at url: URL, keeping: Bool = true) throws -> StandingTranscript? {
        let key = Self.key(session, url)
        guard keeping || standing.held(key) != nil else { return try StandingTranscript.next(after: nil, of: session, at: url) }
        let whole = try standing.nowInPlace(key, isNow: { $0.isNow(at: url) }) { held, _ in try StandingTranscript.next(after: held, of: session, at: url) }
        ends.letGo(key)
        return whole
    }

    static func end(_ session: String, at url: URL, newest count: Int = 64 * 1024, taking: StandingTranscript.Taking? = nil,
                    enough: (StandingTranscript) -> Bool = { _ in true }) throws -> Reading {
        let key = Self.key(session, url)
        if let held = standing.held(key) {
            let whole = try whole(session, at: url)
            return Reading(whole, brought: whole !== held)
        }
        let held = ends.held(key)
        let end = try ends.nowInPlace(key, isNow: { $0.isNow(at: url) && ($0.isWhole || $0.reaches(count) && enough($0)) }) { held, _ in
            try StandingTranscript.end(after: held, of: session, at: url, newest: count, taking: taking, enough: enough)
        }
        if standing.held(key) != nil { ends.letGo(key) }
        return Reading(end, brought: end !== held)
    }

    static func lines(_ session: String, at url: URL, newest count: Int?) throws -> ArraySlice<StandingTranscript.Line> {
        if let count { return try end(session, at: url, newest: count).value?.newest(count) ?? [] }
        guard let whole = try whole(session, at: url) else { throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: url.path]) }
        return whole.lines[...]
    }

    static func saved(at url: URL, keeping: Bool = true) async throws -> Saved {
        Saved(try await now(session(url), at: url, keeping: keeping).value, at: url)
    }

    static func count(at url: URL) throws -> Int {
        try whole(session(url), at: url)?.written ?? 0
    }

    static func letGo(_ session: String, dataRoot: URL) {
        let key = Self.key(session, SessionHistoryReader.liveTranscript(session, in: dataRoot))
        standing.letGo(key)
        ends.letGo(key)
        LaidHistories.letGo(session, dataRoot: dataRoot)
    }

    static func session(_ url: URL) -> String { url.deletingPathExtension().lastPathComponent }

    private static func key(_ session: String, _ url: URL) -> String { session + "\u{1F}" + url.standardizedFileURL.path }
}
