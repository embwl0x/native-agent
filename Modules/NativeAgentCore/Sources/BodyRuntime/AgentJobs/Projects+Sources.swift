import Darwin
import Foundation
import GRDB
import Synchronization
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import DeskCore
import MacNerves
// Blueprint: | `Projects+Sources.swift` | Working folders from jobs, shared folders, successful acts and the local session indexes, with source gaps kept separate |

extension Projects {
    struct Activity: Sendable {
        let at: Date
        let by: String
        let worked: Bool
    }

    struct Sources: Sendable {
        let root: URL
        var folders = [String: Activity]()
        private static let locations = Mutex([URL: [String: Data]]())

        func remember(_ folder: URL, as path: String) {
            guard !Self.locations.withLock({ $0[root]?[path] != nil }), let bookmark = try? folder.bookmarkData() else { return }
            Self.locations.withLock { $0[root, default: [:]][path] = bookmark }
        }

        private func moved(_ path: String) -> String? {
            guard let bookmark = Self.locations.withLock({ $0[root]?[path] }) else { return nil }
            var stale = false
            let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &stale)
            return url?.path
        }

        var gaps = Set<String>()

        mutating func add(_ path: String, _ at: Date, _ by: String, changed: Bool? = nil) {
            let file = changed != nil, worked = changed ?? true
            guard path.hasPrefix("/"), !path.utf8.contains(0) else { return }
            let parent = file ? (path as NSString).deletingLastPathComponent : ""
            var item = stat()
            let folder: String
            if unsafe stat(path, &item) == 0 {
                if item.st_mode & S_IFMT == S_IFDIR { folder = path }
                else if file && item.st_mode & S_IFMT == S_IFREG { folder = parent }
                else { return }
            } else {
                guard errno == ENOENT || errno == ENOTDIR else { gaps.insert("inaccessible paths"); return }
                guard let found = moved(path) ?? (file ? moved(parent) : nil),
                      unsafe stat(found, &item) == 0, item.st_mode & S_IFMT == S_IFDIR else { return }
                folder = found
            }
            if let old = folders[folder], old.worked == worked ? old.at >= at : old.worked { return }
            folders[folder] = Activity(at: at, by: by, worked: worked)
        }

        mutating func jobs(_ root: URL) throws {
            for job in try AgentJobStore(dataRoot: root).jobs() {
                if let path = job.place?.path ?? job.sessionFolder { add(path, job.updatedAt, job.agent) }
                if let tree = job.worktree, tree.discarded != true { add(tree.path, job.updatedAt, job.agent) }
            }
        }

        mutating func codex(_ root: URL) throws {
            let contact = try JobDoors.SessionContact.codex.select(nil, root: root)
            let home = try Presences.CodexLook.home(contact)
            let names = try FileManager.default.contentsOfDirectory(atPath: home.path)
            let states = names.filter { $0.wholeMatch(of: /state_[0-9]+\.sqlite/) != nil }
            guard let name = states.max(by: { $0.compare($1, options: .numeric) == .orderedAscending }) else { gaps.insert("Codex index"); return }
            let state = home.appendingPathComponent(name)
            guard MacControlSensitivePathFence.reason(forPath: state.path) == nil,
                  !connectorPathIsSensitiveData(state, dataRoot: root, turn: nil) else { throw CocoaError(.fileReadNoPermission) }
            try VerifiedPath.confirmNoSymlink(state)
            var config = Configuration()
            config.readonly = true
            let queue = try DatabaseQueue(path: state.path, configuration: config)
            defer { try? queue.close() }
            let dates = try queue.read { db -> [String: Double] in
                let rows = try GRDB.Row.fetchCursor(db, sql: "SELECT cwd, max(updated_at) AS worked FROM threads GROUP BY cwd")
                var dates = [String: Double]()
                while let row = try rows.next() {
                    if let path: String = row["cwd"], let date: Double = row["worked"] { dates[path] = date }
                }
                return dates
            }
            for (path, time) in dates {
                try Task.checkCancellation()
                add(path, Date(timeIntervalSince1970: time), "Codex")
            }
        }

        private struct Session: Decodable { let cwd: String? }
        private static let sessions = StampedMemo<URL, String?>(capacity: 1024)

        mutating func claude(_ local: ClaudeSessions.Local, source: ClaudeSessions.Sources) throws {
            if local.unreadRecords > 0 || local.catalog.unavailable > 0 || !local.catalog.skipped.isEmpty { gaps.insert("Claude index") }
            for session in local.catalog.sessions.values {
                if let date = Presences.ClaudeLook.date(session.updatedAt ?? session.createdAt) { add(session.cwd, date, "Claude Code") }
            }
            for session in local.live.values {
                if let date = Presences.ClaudeLook.date(session.since ?? session.startedAt) { add(session.cwd, date, "Claude Code") }
            }
            let folders: [URL]
            try source.admit(source.home.appendingPathComponent(".claude/projects"))
            do { folders = try source.projects() }
            catch CocoaError.fileReadNoSuchFile { return }
            for folder in folders {
                try Task.checkCancellation()
                do {
                    try VerifiedPath.confirmNoSymlink(folder)
                    let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])
                    for file in files where file.pathExtension == "jsonl" {
                        let id = file.deletingPathExtension().lastPathComponent
                        guard UUID(uuidString: id) != nil, local.catalog.sessions[id] == nil, local.live[id] == nil else { continue }
                        do {
                            guard let date = try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { continue }
                            let path = try Self.sessions.value(for: file, stamps: { [SnapshotTailOpLog.fileStamp(file)] }) { () throws -> String? in
                                let handle = try FileSystemActions.openRegularReadHandle(file)
                                defer { try? handle.close() }
                                let size = try handle.seekToEnd()
                                var cwd: String?
                                _ = try ClaudeSessions.Sources.rows(handle, before: size, budget: size, limit: .max) { row, _ in
                                    if case .whole(let bytes) = row {
                                        cwd = try? JSONDecoder().decode(Session.self, from: bytes).cwd
                                    }
                                    return cwd == nil
                                }
                                return cwd
                            }
                            if let path { add(path, date, "Claude Code") }
                        } catch { gaps.insert("Claude session") }
                    }
                } catch { gaps.insert("Claude folder") }
            }
        }
    }

    @concurrent static func sources(_ root: URL, turn: Turn) async throws -> Sources {
        async let activity = ExperienceStore.at(root).workPaths()
        async let local = Presences.at(root).claude()
        var result = Sources(root: root)
        do { try result.jobs(root) } catch { result.gaps.insert("jobs") }
        do {
            let shared = try MacChatFiles.sharedFolders(root)
            if shared.unavailable > 0 { result.gaps.insert("shared folders") }
            for (path, date) in shared.paths { result.add(path, date, "user") }
        } catch { result.gaps.insert("shared folders") }
        let connected = try? AgentPeerStore(dataRoot: root).list()
        if connected == nil { result.gaps.insert("contacts") }
        if connected?.contains(where: { JobDoors.SessionContact.codex.serves($0, root: root) }) == true {
            do { try result.codex(root) } catch { result.gaps.insert("Codex index") }
        }
        if connected?.contains(where: { JobDoors.SessionContact.claude.serves($0, root: root) }) == true {
            do {
                _ = try JobDoors.SessionContact.claude.select(nil, root: root)
                let sessions = try await local
                try result.claude(sessions, source: .init(home: InstallPaths.current.home, root: root, turn: turn))
            } catch { result.gaps.insert("Claude index") }
        }
        for presence in await Presences.at(root).known().presences {
            if let path = presence.folder, let date = presence.stopped ?? presence.since { result.add(path, date, presence.name) }
        }
        do {
            for (path, work) in try await activity where !DeskThing.isScratch(path) {
                result.add(path, work.changedAt ?? work.at, "agent", changed: work.changedAt != nil)
            }
        } catch { result.gaps.insert("file activity") }
        try Task.checkCancellation()
        return result
    }
}
