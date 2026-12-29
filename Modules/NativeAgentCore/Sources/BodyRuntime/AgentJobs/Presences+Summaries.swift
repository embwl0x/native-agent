import Foundation
import MacNerves
import SQLite3
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `Presences+Summaries.swift` | On request, the latest Claude exchange and the active or most recent top-level session summaries of a connected Antigravity |

extension Presences {
    static func includingChats(_ value: Reading, root: URL, excluding: String?) -> Reading {
        var result = value
        do {
            let chats = try ChatHistoryIndex.shared(dataRoot: root).asks()
            result.presences += chats.presences.filter { $0.session != excluding }
            result.unread.merge(chats.unread) { first, _ in first }
        } catch { result.unread["Chat"] = error.localizedDescription }
        return result
    }

    struct Summary {
        let stamp: SnapshotTailOpLog.FileStamp
        let briefs: ClaudeSessions.Sources.Briefs
        let standing: SessionStory.Standing
        let title: String?
        let model: String?
        let tail: ClaudeSessions.Sources.Tail
    }

    func summary(_ id: String, path: URL, sources: ClaudeSessions.Sources, saved: ClaudeSessions.Sources.Saved?,
                 jobs: [AgentJob], standing: SessionStory.Standing) throws -> ClaudeSessions.Sources.Tail {
        let stamp = SnapshotTailOpLog.fileStamp(path)
        try sources.admit(path)
        let briefs = sources.briefs(id, in: jobs)
        if let held = claudeSummaries[id], stamp == held.stamp, briefs == held.briefs, standing == held.standing,
           saved?.title == held.title, saved?.model == held.model { return held.tail }
        let file = try FileSystemActions.openRegularReadHandle(path)
        defer { try? file.close() }
        let tail = try sources.tail(file, size: file.seekToEnd(), saved: saved, briefs: briefs, standing: standing)
        if let stamp, case .present = stamp, stamp == SnapshotTailOpLog.fileStamp(path), claudeLook.local.transcripts[id] == path || saved != nil {
            claudeSummaries[id] = Summary(stamp: stamp, briefs: briefs, standing: standing, title: saved?.title, model: saved?.model, tail: tail)
        }
        return tail
    }

    func summarizing(_ value: Reading, sources: ClaudeSessions.Sources, jobs: [AgentJob]) throws -> Reading {
        var reading = value
        lazy var folders = Result { try sources.projects() }
        for index in reading.presences.indices {
            var here = reading.presences[index]
            guard here.known == .recorded(.claude) else { continue }
            try Task.checkCancellation()
            do {
                let local = claudeLook.local
                let path = try local.transcripts[here.session] ?? sources.transcript(here.session, in: folders.get())
                if here.exchange.id != nil && claudeLook.holds(here.session, at: path) {
                    try sources.admit(path)
                    continue
                }
                let last = try summary(here.session, path: path, sources: sources, saved: local.catalog.sessions[here.session],
                                       jobs: jobs, standing: here.standing)
                if here.standing != .working || last.ended == .going || last.ended == .waiting { here.take(last) }
                reading.presences[index] = here
            } catch is CancellationError { throw CancellationError() }
            catch {
                reading.unread["Claude Code " + here.session] = error.localizedDescription
                reading.presences[index].request = nil
                reading.presences[index].asked = nil
                reading.presences[index].exchange = .init()
                reading.presences[index].progress = nil
            }
        }
        return reading
    }

    static func summaries(_ peer: AgentPeerContact, sources: ClaudeSessions.Sources, place: Projects.Place?) throws -> [Presence] {
        let file = sources.home.appendingPathComponent(".gemini/antigravity-cli/conversation_summaries.db")
        for suffix in ["", "-wal", "-shm", "-journal"] {
            let url = URL(fileURLWithPath: file.path + suffix)
            guard url.resolvingSymlinksInPath().path == url.path else { throw JobRefusal("The summary database path changed.") }
            try sources.admit(url)
        }
        let journals = ["-wal", "-shm", "-journal"].map { file.path + $0 }
        func standalone() -> Bool { journals.allSatisfy { SnapshotTailOpLog.fileStamp(path: $0) == .absent } }
        let stamp = SnapshotTailOpLog.fileStamp(file)
        let alone = standalone()
        let path = alone ? file.absoluteString + "?immutable=1" : file.path
        var connection: OpaquePointer?
        defer { unsafe sqlite3_close(connection) }
        guard unsafe sqlite3_open_v2(path, &connection, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
              let db = unsafe connection else { throw JobDoorFailure("I couldn't open the Antigravity CLI summary database.") }
        let sql = """
            SELECT conversation_id, title, preview, status, not_fully_idle, workspace_uris,
                   (julianday(last_modified_time) - 2440587.5) * 86400 AS moved,
                   (julianday(last_user_input_time) - 2440587.5) * 86400, last_user_input_step_index
            FROM conversation_summaries WHERE parent_conversation_id = '' AND killed = 0
            ORDER BY not_fully_idle DESC, moved DESC, conversation_id
            """
        var cursor: OpaquePointer?
        defer { unsafe sqlite3_finalize(cursor) }
        guard unsafe sqlite3_prepare_v2(db, sql, -1, &cursor, nil) == SQLITE_OK, let row = unsafe cursor else {
            throw JobDoorFailure("I couldn't read the Antigravity CLI summary fields.")
        }
        func text(_ column: Int32) -> String? {
            guard let bytes = unsafe sqlite3_column_text(row, column) else { return nil }
            return unsafe String(cString: bytes)
        }
        func date(_ column: Int32) -> Date? {
            guard unsafe sqlite3_column_type(row, column) != SQLITE_NULL else { return nil }
            return Date(timeIntervalSince1970: unsafe sqlite3_column_double(row, column))
        }
        var found: [Presence] = []
        while true {
            try Task.checkCancellation()
            let step = unsafe sqlite3_step(row)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else { throw JobDoorFailure("Antigravity CLI summaries stopped at SQLite code \(step).") }
            let active = unsafe sqlite3_column_int(row, 4) != 0
            if !active, !found.isEmpty { break }
            let encoded = text(5) ?? ""
            let paths: [String] = try encoded.isEmpty ? [] : JSONDecoder().decode([String].self, from: Data(encoded.utf8))
            let folders = paths.compactMap { path -> String? in
                guard let url = URL(string: path), url.isFileURL, url.host?.isEmpty != false else { return nil }
                return url.standardizedFileURL.path
            }
            let folder = folders.first { place?.contains($0) != false }
            if place != nil, folder == nil { continue }
            guard let id = SessionStory.identifier(text(0).map(JSONValue.string)) else { throw JobDoorFailure("Unreadable Antigravity session ID.") }
            let standing: SessionStory.Standing = !active && text(3) == "CASCADE_RUN_STATUS_IDLE" ? .idle : .unknown
            let progress = Presence.kept(text(2), 480).map { "preview " + $0 }
            var here = Presence(peer: peer.id, name: peer.name, session: id, title: Presence.kept(text(1), 480),
                                folder: Presence.kept(folder, 1_440), standing: standing, known: .summary, progress: progress, moved: date(6))
            here.exchange.askedAt = date(7)
            here.exchange.id = text(8).flatMap(Int.init).map { String($0) }
            if active { here.why = Presence.kept(text(3), 80) }
            found.append(here)
        }
        guard !alone || (stamp != nil && stamp == SnapshotTailOpLog.fileStamp(file) && standalone()) else {
            throw JobDoorFailure("The Antigravity CLI summary database changed during the read.")
        }
        return found
    }
}
