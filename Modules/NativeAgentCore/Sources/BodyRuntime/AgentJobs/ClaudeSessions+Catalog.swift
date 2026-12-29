import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `ClaudeSessions+Catalog.swift` | Join Claude desktop's index with the sessions Claude Code's own records say are open, reading again only what changed; say each session's head and what was last asked, and give the story of one clear match |

extension ClaudeSessions {
    struct Kept<Value: Sendable>: Sendable {
        let stamp: SnapshotTailOpLog.FileStamp?
        let value: Value?
    }

    struct Local: Sendable {
        var live: [String: Live] = [:]
        var unreadRecords = 0
        var catalog = Sources.Catalog()
        var transcripts: [String: URL] = [:]
        var presences: [String: Presence] = [:]
        fileprivate var records: [String: Kept<Live>] = [:]
        fileprivate var index: [String: Kept<Sources.IndexEntry>] = [:]

        var ids: Set<String> { Set(live.keys).union(catalog.sessions.keys) }

        var complete: Bool { unreadRecords == 0 && catalog.unavailable == 0 && catalog.skipped.isEmpty }

        func resolve(_ prefix: String) throws -> String {
            guard complete else {
                throw JobRefusal("I couldn't check every Claude Code session. Use the full ID from claude.sessions.")
            }
            let matches = ids.filter { $0.hasPrefix(prefix) }
            guard let id = matches.first else { throw JobRefusal("No matching Claude Code session. Check claude.sessions.") }
            guard matches.count == 1 else { throw JobRefusal("Several sessions start that way. Use a longer ID from claude.sessions.") }
            return id
        }

        func session(_ id: String) throws -> Live? {
            if let row = live[id] { return row }
            guard unreadRecords == 0 else {
                throw JobDoorFailure("\(unreadRecords) of Claude Code's running-session records could not be read. See claude.sessions before choosing a session.")
            }
            return nil
        }

        func standing(_ id: String) -> SessionStory.Standing {
            presences[id]?.standing ?? (unreadRecords == 0 ? .closed : .unknown)
        }
    }
}

extension ClaudeSessions.Sources {
    typealias Fields = ClaudeSessions.Fields

    struct Saved: Sendable {
        let id: String
        let cwd: String
        let title: String?
        let archived: Bool
        let createdAt: Int64?
        let updatedAt: Int64?
        let model: String?
        let needsAction: String?
    }

    fileprivate enum IndexEntry: Decodable, Sendable {
        case desktop(String?)
        case session(Saved)

        private enum Key: String, CodingKey {
            case sessionId, cliSessionId, cwd, isArchived, title, model, createdAt, lastActivityAt, postTurnSummary, lastAssistantUuid,
                 needsAction = "needs_action", summarizes = "summarizes_uuid"
        }

        init(from decoder: Decoder) throws {
            let row = try decoder.container(keyedBy: Key.self)
            let cli = try row.decodeIfPresent(String.self, forKey: .cliSessionId)
            if cli == nil, row.contains(.cliSessionId) {
                self = .desktop(nil)
                return
            }
            let cwd = try row.decode(String.self, forKey: .cwd)
            let archived = try row.decode(Bool.self, forKey: .isArchived)
            guard cwd.hasPrefix("/") else { throw JobDoorFailure("Invalid Claude Code session folder.") }
            guard let cli else {
                self = .desktop(try row.decode(String.self, forKey: .sessionId))
                return
            }
            guard let id = SessionStory.identifier(.string(cli)) else { throw JobDoorFailure("Invalid Claude Code session ID.") }
            func value(_ key: Key) throws -> JSONValue? { try row.decodeIfPresent(JSONValue.self, forKey: key) }
            let summary = try? row.nestedContainer(keyedBy: Key.self, forKey: .postTurnSummary)
            let summarizes = (try? summary?.decode(JSONValue.self, forKey: .summarizes))?.nonblankString
            let newest = (try? value(.lastAssistantUuid))?.nonblankString
            let needsAction = summarizes == nil || newest == nil || summarizes == newest
                ? (try? summary?.decode(JSONValue.self, forKey: .needsAction))?.nonblankString : nil
            self = .session(Saved(id: id, cwd: cwd, title: try value(.title)?.nonblankString, archived: archived,
                                  createdAt: ClaudeSessions.milliseconds(try value(.createdAt)),
                                  updatedAt: ClaudeSessions.milliseconds(try value(.lastActivityAt)),
                                  model: try value(.model)?.nonblankString, needsAction: needsAction))
        }
    }

    struct Catalog: Sendable {
        fileprivate(set) var sessions: [String: Saved] = [:]
        fileprivate(set) var skipped: [String] = []
        fileprivate(set) var unavailable = 0
    }

    static func standing(_ status: String?) -> SessionStory.Standing {
        switch status {
        case "busy"?: .working
        case "waiting"?: .waiting
        case "idle"?: .idle
        default: .unknown
        }
    }

    static func stamp(_ milliseconds: Int64?) -> String? {
        SessionStory.stamp(seconds: milliseconds.map { Double($0) / 1_000 })
    }

    @concurrent func list(_ input: Fields, local: ClaudeSessions.Local) async throws -> ClaudeSessionList {
        let limit = try Self.limit(input, defaultCount: 10, maximum: 25, reach: turn.reach)
        let saved = local.catalog, live = local.live
        let archived = input["archived"] == .bool(true)
        let search = input["search"]?.nonblankString
        let terms = search?.split(whereSeparator: \.isWhitespace) ?? []
        let rows = local.ids.compactMap { id -> (id: String, live: ClaudeSessions.Live?, kept: Saved?, title: String?, at: Int64?)? in
            let running = live[id], kept = saved.sessions[id]
            guard (kept?.archived ?? false) == archived else { return nil }
            let title = kept?.title ?? running?.name
            let places = [title, running?.name, running?.cwd ?? kept?.cwd, id].compactMap(\.self)
            guard terms.allSatisfy({ term in places.contains { $0.localizedCaseInsensitiveContains(term) } }) else { return nil }
            return (id, running, kept, title, kept?.updatedAt ?? running?.startedAt)
        }.sorted { lhs, rhs in
            if (lhs.live != nil) != (rhs.live != nil) { return lhs.live != nil }
            let left = lhs.at ?? Int64.min, right = rhs.at ?? Int64.min
            return left == right ? lhs.id < rhs.id : left > right
        }
        let start: Int
        if let cursor = input["cursor"] {
            let id: String?
            if let prefix = SessionStory.shortID(cursor) { id = try local.resolve(prefix) }
            else { id = SessionStory.identifier(cursor) }
            guard let id, let index = rows.firstIndex(where: { $0.id == id }) else {
                throw JobRefusal("That cursor is no longer in this Claude session list. Read the first page with the same filters.")
            }
            start = index + 1
        } else { start = 0 }
        let page = rows.dropFirst(start).prefix(limit)
        let jobs = try? AgentJobStore(dataRoot: root).jobs()
        var sessions: [ClaudeSession] = []
        lazy var folders = Result { try projects() }
        for found in page {
            try Task.checkCancellation()
            var last = Tail(), unread = false
            do {
                let path = try local.transcripts[found.id] ?? transcript(found.id, in: folders.get())
                last = try await Presences.at(root).summary(found.id, path: path, sources: self, saved: found.kept,
                                                            jobs: jobs ?? [], standing: local.standing(found.id))
            } catch is CancellationError { throw CancellationError() }
            catch { unread = true }
            let about = head(saved: found.kept, tail: last, name: found.live?.name, cwd: found.live?.cwd, startedAt: found.live?.startedAt,
                             standing: local.standing(found.id))
            var entry = ClaudeSession(found.id, about)
            entry.reachable = found.live != nil ? true : local.unreadRecords == 0 ? false : nil
            if let name = found.live?.name, name != about.title { entry.name = SessionStory.clip(Told(name), 480).text }
            Self.waits(live: found.live, saved: found.kept, presence: local.presences[found.id], into: &entry)
            if let asked = last.asked, !asked.isEmpty {
                entry.lastAsked = asked
                entry.lastAskedAt = last.askedAt
            }
            entry.latest = last.latest
            if unread { entry.lastAskedUnavailable = true }
            sessions.append(entry)
        }
        let next = start + page.count < rows.count ? page.last?.id : nil
        var result = ClaudeSessionList(sessions: sessions, nextCursor: next, archived: archived,
            skippedLiveRows: local.unreadRecords == 0 ? nil : local.unreadRecords,
            skippedIndexFiles: saved.skipped.isEmpty ? nil : Array(saved.skipped.prefix(3)),
            unavailableIndexFolders: saved.unavailable == 0 ? nil : saved.unavailable, jobsUnavailable: jobs == nil ? true : nil)
        if let search, start == 0, let pick = SessionStory.pick(search, titles: rows.map { $0.title }) {
            let picked = rows[pick.index].id
            result.picked = .init(session: picked, why: local.complete ? pick.why : pick.why + " among readable sessions")
            do {
                result.story = try await read(picked, input: [:], local: local, jobs: jobs, beside: SessionStory.size(result)).session
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                result.storyUnavailable = error.localizedDescription
            }
        }
        return result
    }

    static func waits(live: ClaudeSessions.Live?, saved: Saved?, presence: Presence?, into entry: inout ClaudeSession) {
        entry.needsAction = saved?.needsAction.map { SessionStory.clip(Told($0), 480).text }
        entry.waitingFor = live?.waitingFor.map { SessionStory.clip(Told($0), 480).text }
        entry.question = presence?.question
        entry.standingSince = presence?.since.map { NativeTimestampFormat.plainZulu($0) }
    }

    func head(saved: Saved?, tail: Tail, name: String?, cwd: String?, startedAt: Int64?,
              standing: SessionStory.Standing) -> SessionStory.Head {
        let moved = [Self.stamp(saved?.updatedAt), tail.at].compactMap(\.self)
            .max { (NativeTimestampFormat.parseISO8601FractionalFirst($0) ?? .distantPast)
                < (NativeTimestampFormat.parseISO8601FractionalFirst($1) ?? .distantPast) }
        return SessionStory.Head(title: saved?.title ?? tail.title ?? name, folder: cwd ?? saved?.cwd ?? tail.cwd,
                                 model: saved?.model ?? tail.model, began: Self.stamp(saved?.createdAt),
                                 moved: moved ?? Self.stamp(startedAt), standing: standing)
    }

    @concurrent func reading(_ held: ClaudeSessions.Local) async throws -> ClaudeSessions.Local {
        var local = held
        try registry(&local)
        try catalog(&local)
        return local
    }

    private func registry(_ local: inout ClaudeSessions.Local) throws {
        let folder = home.appendingPathComponent(".claude/sessions", isDirectory: true)
        var kept: [String: ClaudeSessions.Kept<ClaudeSessions.Live>] = [:]
        (local.live, local.unreadRecords) = ([:], 0)
        for file in try files(in: folder) ?? [] where file.pathExtension == "json" {
            guard let record = holding(file, in: local.records, { try live($0) }) else { continue }
            kept[file.path] = record
            guard var row = record.value else {
                local.unreadRecords += 1
                continue
            }
            guard row.name?.hasPrefix(ClaudeSessions.CLI.relayNamePrefix) != true else { continue }
            do { row.process = try Int32(exactly: row.pid).flatMap { try ContactCaller.running($0) } }
            catch {
                local.unreadRecords += 1
                continue
            }
            guard row.process != nil else { continue }
            if let other = local.live[row.id], (other.since ?? 0) >= (row.since ?? 0) { continue }
            local.live[row.id] = row
        }
        local.records = kept
    }

    private func holding<Value: Sendable>(_ file: URL, in held: [String: ClaudeSessions.Kept<Value>],
                                       _ read: (URL) throws -> Value) -> ClaudeSessions.Kept<Value>? {
        let stamp = SnapshotTailOpLog.fileStamp(file)
        if stamp == .absent { return nil }
        if let stamp, let known = held[file.path], known.stamp == stamp { return known }
        return .init(stamp: stamp, value: try? read(file))
    }

    private func bytes(_ handle: FileHandle, limit: Int) throws -> Data {
        defer { try? handle.close() }
        guard let bytes = try handle.read(upToCount: limit + 1), bytes.count <= limit else {
            throw JobDoorFailure("A Claude Code record was empty or too large.")
        }
        return bytes
    }

    private func live(_ file: URL) throws -> ClaudeSessions.Live {
        guard let row = try JSONValue.parse(bytes(open(file), limit: 128 * 1024)).objectValue, let id = SessionStory.identifier(row["sessionId"]),
              let pid = row["pid"]?.exactIntegerValue, pid > 0, let cwd = row["cwd"]?.stringValue, cwd.hasPrefix("/") else {
            throw JobDoorFailure("A running-session record does not name its session.")
        }
        return .init(id: id, pid: pid, name: row["name"]?.nonblankString, cwd: cwd, status: row["status"]?.nonblankString,
                     waitingFor: row["waitingFor"]?.nonblankString, startedAt: ClaudeSessions.milliseconds(row["startedAt"]),
                     since: ClaudeSessions.milliseconds(row["statusUpdatedAt"] ?? row["updatedAt"] ?? row["startedAt"]),
                     socket: row["messagingSocketPath"]?.nonblankString.map { "uds:" + $0 })
    }

    private func files(in folder: URL) throws -> [URL]? {
        do { return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) }
        catch CocoaError.fileReadNoSuchFile { return nil }
    }

    static func indexFolder(_ home: URL) -> URL {
        home.appendingPathComponent("Library/Application Support/Claude/claude-code-sessions", isDirectory: true)
    }

    private func catalog(_ local: inout ClaudeSessions.Local) throws {
        var catalog = Catalog()
        func entries(_ directory: URL) -> [URL] {
            do {
                guard try directory.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { return [] }
                return try files(in: directory) ?? []
            } catch CocoaError.fileReadNoSuchFile {
                return []
            } catch {
                catalog.unavailable += 1
                return []
            }
        }
        let decoder = JSONDecoder()
        var kept: [String: ClaudeSessions.Kept<IndexEntry>] = [:]
        for account in entries(Self.indexFolder(home)) {
            for org in entries(account) {
                var admission: Result<Void, any Error>?
                for file in entries(org) where file.lastPathComponent.hasPrefix("local_") && file.pathExtension == "json" {
                    try Task.checkCancellation()
                    guard let entry = holding(file, in: local.index, { file in
                        let admitted = admission ?? Result { try admit(org) }
                        admission = admitted
                        try admitted.get()
                        return try decoder.decode(IndexEntry.self, from: bytes(FileSystemActions.openRegularReadHandle(file), limit: 8 * 1024 * 1024))
                    }) else { continue }
                    kept[file.path] = entry
                    switch entry.value {
                    case nil: catalog.skipped.append(file.lastPathComponent)
                    case .desktop(let id)?:
                        if let id, id != file.deletingPathExtension().lastPathComponent
                            || SessionStory.identifier(.string(String(id.dropFirst("local_".count)))) == nil {
                            catalog.skipped.append(file.lastPathComponent)
                        }
                    case .session(let row)?:
                        if let previous = catalog.sessions[row.id],
                           (previous.updatedAt ?? Int64.min) >= (row.updatedAt ?? Int64.min) { continue }
                        catalog.sessions[row.id] = row
                    }
                }
            }
        }
        local.catalog = catalog
        local.index = kept
    }
}
