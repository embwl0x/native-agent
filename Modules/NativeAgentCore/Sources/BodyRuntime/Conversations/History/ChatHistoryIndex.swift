import CryptoKit
import Darwin
import Foundation
import GRDB
import Synchronization
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import DeskCore
// Blueprint: | `ChatHistoryIndex.swift` | Hash shared transcript rows for search and stream SQLite projections and receipts back in manifest order |

public final class ChatHistoryIndex: Sendable {
    static let projector = "history-projection-5"

    static let schema = 4

    public static func shared(dataRoot: URL) -> ChatHistoryIndex {
        let root = dataRoot.resolvingSymlinksInPath().standardizedFileURL
        return registry.withLock { indices in
            if let index = indices[root.path] { return index }
            let index = ChatHistoryIndex(dataRoot: root)
            indices[root.path] = index
            return index
        }
    }

    public static func absorb(_ file: URL, dataRoot: URL) {
        let index = shared(dataRoot: dataRoot)
        index.pending.withLock { pending in
            pending.paths.insert(file)
            if pending.worker == nil {
                pending.worker = Task.detached(priority: .utility) { index.absorbPending() }
            }
        }
    }

    private func absorbPending() {
        while let file = pending.withLock({ pending -> URL? in
            if let file = pending.paths.popFirst() { return file }
            pending.worker = nil
            return nil
        }) {
            do { try ensureAbsorbed(at: file) }
            catch is CancellationError { }
            catch { noteStoreError(error) }
        }
        NotificationCenter.default.post(Absorbed())
    }

    struct Absorbed: BodySignal {}

    static func joinPendingAbsorptions() async {
        for index in registry.withLock({ Array($0.values) }) {
            while let worker = index.pending.withLock({ $0.worker }) {
                await worker.value
            }
        }
    }

    struct LaunchInventory: Sendable {
        let started: Date
        let hot: [URL]
        let archivedIDs: Set<String>
        var versions: [URL: SnapshotTailOpLog.FileStamp] = [:]
        let files: Int
        var repairs: [URL] = []
    }

    func prepareLaunch() throws -> LaunchInventory {
        let started = Date()
        return try absorption.withLock { _ in
            try Task.checkCancellation()
            let catalog = try ChatSessionRetention.archiveTranscriptCatalog(dataRoot: dataRoot)
            let hot: [URL]
            do {
                hot = try FileManager.default.contentsOfDirectory(
                    at: dataRoot.appendingPathComponent("chat/messages", isDirectory: true),
                    includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey],
                    options: [.skipsHiddenFiles]
                ).filter { $0.pathExtension == "jsonl" }
            } catch CocoaError.fileReadNoSuchFile { hot = [] }
            let files = hot + catalog.files.values.flatMap { $0 }
            var inventory = LaunchInventory(started: started, hot: hot, archivedIDs: catalog.sessionIDs, files: files.count)
            var present = Set<String>()
            var readable: [(path: String, file: URL, stamp: Stamp)] = []
            for (offset, file) in files.enumerated() {
                try Task.checkCancellation()
                let path = key(file)
                var info = stat()
                var result = unsafe lstat(file.path, &info)
                if result == 0, info.st_mode & S_IFMT == S_IFLNK {
                    result = unsafe stat(file.path, &info)
                } else if result == 0, offset < hot.count, info.st_mode & S_IFMT == S_IFREG {
                    inventory.versions[file] = SnapshotTailOpLog.FileStamp(info)
                }
                guard result == 0 else {
                    let code = errno
                    if code != ENOENT && code != ENOTDIR { present.insert(path) }
                    noteStoreError(NSError(domain: NSPOSIXErrorDomain, code: Int(code)))
                    continue
                }
                guard present.insert(path).inserted else { continue }
                guard access(file.path, R_OK) == 0 else {
                    noteStoreError(CocoaError(.fileReadNoPermission))
                    continue
                }
                readable.append((path, file, Stamp(info)))
            }
            do {
                let (current, missing) = try launchStamps(present: present)
                try Task.checkCancellation()
                inventory.repairs = readable.compactMap { current[$0.path] == $0.stamp ? nil : $0.file }
                if !missing.isEmpty { try prune(missing) }
            } catch is CancellationError { throw CancellationError() }
            catch { noteStoreError(error) }
            return inventory
        }
    }

    func repairHistory(_ inventory: LaunchInventory) async {
        let before = parsedCount()
        for file in inventory.repairs {
            if Task.isCancelled { return }
            do { try ensureAbsorbed(at: file) }
            catch is CancellationError { return }
            catch { noteStoreError(error) }
            await Task.yield()
        }
        let parsed = parsedCount() - before
        let seconds = Date().timeIntervalSince(inventory.started)
        let storeError = self.storeError.withLock { $0 }
        OrganPulse.record("history_index", found: parsed,
            note: "\(inventory.files) transcripts, \(inventory.repairs.count) candidates, \(parsed) new lines, \(String(format: "%.1f", seconds)) s"
                + (storeError.map { "; not durable: \($0)" } ?? ""))
    }

    public func ownerActivity(since: Date, until: Date, telegramOwnerUserId: Int64?) throws -> [(at: Date, door: String)] {
        let owner = telegramOwnerUserId.map(String.init)
        return try readExisting { db in
            var seen: Set<String> = []
            return try Row.fetchAll(db, sql: """
                SELECT instant, route, COALESCE(message_id, identity, hex(hash)) AS id
                FROM line WHERE valid = 1 AND shape = 2 AND role = 'user' AND mechanical = 0
                    AND (author = 'owner' OR (author = ? AND route = 'telegram'))
                    AND instant >= ? AND instant <= ? ORDER BY instant
                """, arguments: [owner, since.timeIntervalSince1970, until.timeIntervalSince1970])
                .compactMap { row in
                    let instant: Double = row["instant"], door: String = row["route"] ?? "chat"
                    let id: String = row["id"]
                    guard seen.insert(door + ":" + id).inserted else { return nil }
                    return (at: Date(timeIntervalSince1970: instant), door: door)
                }
        } ?? []
    }

    func readExisting<T>(_ read: (Database) throws -> T) throws -> T? {
        let path = dataRoot.appendingPathComponent("chat/index/history.sqlite")
        guard FileManager.default.fileExists(atPath: path.path) else { return nil }
        var configuration = Configuration()
        configuration.readonly = true
        let database = try DatabaseQueue(path: path.path, configuration: configuration)
        return try database.read(read)
    }

    func rows(at file: URL, receipts: Bool) throws -> [ChatHistorySearchRow] {
        try absorption.withLock { _ in try materialize(absorbLines(at: file), receipts: receipts) }
    }

    private func ensureAbsorbed(at file: URL) throws {
        try absorption.withLock { _ in _ = try absorbLines(at: file) }
    }

    private func statReadable(_ file: URL) throws -> stat {
        var info = stat()
        guard unsafe stat(file.path, &info) == 0 else { throw CocoaError(.fileReadNoSuchFile) }
        guard access(file.path, R_OK) == 0 else { throw CocoaError(.fileReadNoPermission) }
        return info
    }

    private func absorbLines(at file: URL) throws -> [Data] {
        let path = key(file)
        let info = try statReadable(file)
        let stamp = Stamp(info)
        let previous = try reusableManifest(path, stamp: stamp)
        if let previous, previous.stamp == stamp { return previous.lines }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var openedInfo = info
        guard unsafe fstat(handle.fileDescriptor, &openedInfo) == 0 else { throw CocoaError(.fileReadUnknown) }
        return try absorb(handle, path: path, stamp: Stamp(openedInfo), previous: previous)
    }


    private func absorb(_ handle: FileHandle, path: String, stamp: Stamp, previous: Manifest?) throws -> [Data] {
        var start = 0
        var lines: [Data] = []
        if let previous, previous.stamp.inode == stamp.inode, stamp.size > previous.stamp.size,
           try self.known(previous.lines).count == Set(previous.lines).count {
            start = previous.absorbed
            lines = Array(previous.lines.prefix(previous.terminated))
        }
        try handle.seek(toOffset: UInt64(start))
        let data = try handle.read(upToCount: max(0, stamp.size - start)) ?? Data()
        var unseen: [(hash: Data, bytes: Data)] = []
        func take(_ bytes: Data) {
            let hash = Data(SHA256.hash(data: bytes).prefix(16))
            lines.append(hash)
            unseen.append((hash, bytes))
        }
        let cursor = ContactThread.visitCompleteRows(in: data, take)
        let terminated = lines.count
        let absorbed = start + (cursor - data.startIndex)
        if cursor < data.endIndex { take(data[cursor...]) }

        var known = try known(unseen.map(\.hash))
        unseen.removeAll { known.contains($0.hash) }
        for batch in stride(from: 0, to: unseen.count, by: 64) {
            var projected: [Data: ChatHistorySearchRow] = [:]
            var receipts: [Data: Receipt] = [:]
            let catalog = try AppActions.policyCatalog(dataRoot: dataRoot, turn: nil)
            TurnTraceBus.fireFromContext(kind: "history.projection.catalog", payload: .object([
                "bindings": .int(Int64(catalog.count)),
                "batchRows": .int(Int64(min(64, unseen.count - batch))),
            ]), turn: nil)
            for (hash, bytes) in unseen[batch..<min(batch + 64, unseen.count)] where !known.contains(hash) && projected[hash] == nil {
                try Task.checkCancellation()
                guard let line = String(data: bytes, encoding: .utf8) else {
                    throw CocoaError(.fileReadInapplicableStringEncoding)
                }
                let (row, receipt) = ToolDispatcher.chatHistorySearchRow(line, catalog: catalog)
                projected[hash] = row
                if let receipt { receipts[hash] = try Receipt(receipt) }
            }
            try store(path: path, manifest: nil, projected: projected, receipts: receipts)
            known.formUnion(projected.keys)
        }
        let manifest = Manifest(stamp: stamp, absorbed: absorbed, terminated: terminated, lines: lines)
        try store(path: path, manifest: manifest, projected: [:], receipts: [:])
        return lines
    }

    private func materialize(_ lines: [Data], receipts: Bool) throws -> [ChatHistorySearchRow] {
        guard !lines.isEmpty else { return [] }
        return try openDatabase().read { db in
            var rows: [Data: ChatHistorySearchRow] = [:]
            let decoder = JSONDecoder()
            let select = receipts ? """
                SELECT l.*, r.content AS receipt_content, r.searchable AS receipt_searchable,
                       r.instant AS receipt_instant, r.peer AS receipt_peer
                FROM line l LEFT JOIN receipt r ON r.hash = l.hash
                """ : "SELECT l.* FROM line l"
            func prepare(_ count: Int) throws -> Statement {
                let marks = String(repeating: "?,", count: count - 1) + "?"
                return try db.makeStatement(sql: "\(select) WHERE l.hash IN (\(marks))")
            }
            let batchSize = min(256, lines.count)
            let fullBatch = try prepare(batchSize)
            for start in stride(from: 0, to: lines.count, by: batchSize) {
                let hashes = lines[start..<min(start + batchSize, lines.count)]
                let statement = hashes.count == batchSize ? fullBatch : try prepare(hashes.count)
                let cursor = try Row.fetchCursor(statement, arguments: StatementArguments(hashes))
                while let line = try cursor.next() {
                    func column<T: DatabaseValueConvertible>(_ name: String) throws -> T {
                        try line.decode(T.self, forColumn: name)
                    }
                    let role: String? = try column("role"), messageId: String? = try column("message_id")
                    let raw: String? = try column("raw_content")
                    let content = try (column("content") as String?) ?? (role?.lowercased() == "tool" ? "" : raw ?? "")
                    let searchable = try (column("searchable") as String?) ?? content
                    let recorded: Data? = try column("attribution")
                    let attribution = try recorded.map { try decoder.decode(MessageAttribution.self, from: $0) }
                    var row = try ChatHistorySearchRow(valid: column("valid"), identity: (column("identity") as String?) ?? messageId ?? "",
                        role: role, runId: column("run_id"), messageId: messageId, timestamp: column("timestamp"), rawContent: raw,
                        content: content, searchable: searchable,
                        instant: (column("instant") as Double?).map(Date.init(timeIntervalSince1970:)),
                        author: column("author"), route: column("route"), peer: column("peer"), tool: column("tool"),
                        displayPrefix: column("display_prefix"), shape: column("shape"), mechanical: column("mechanical"),
                        attribution: attribution)
                    if receipts, row.isToolRow {
                        guard let content = try column("receipt_content") as Data? else { throw CocoaError(.fileReadCorruptFile) }
                        row = try Receipt(content: content, searchable: column("receipt_searchable"),
                                          instant: column("receipt_instant"), peer: column("receipt_peer")).applied(to: row)
                    }
                    let hash: Data = try column("hash")
                    rows[hash] = row
                }
            }
            return try lines.map {
                guard let row = rows[$0] else { throw CocoaError(.fileReadNoSuchFile) }
                return row
            }
        }
    }


    struct Stamp: Equatable {
        var inode: UInt64
        var size: Int
        var modified: Double

        init(inode: UInt64, size: Int, modified: Double) {
            (self.inode, self.size, self.modified) = (inode, size, modified)
        }

        init(_ info: stat) {
            self.init(inode: UInt64(info.st_ino), size: Int(info.st_size),
                      modified: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9)
        }
    }

    private struct Manifest {
        var stamp: Stamp
        var absorbed: Int
        var terminated: Int
        var lines: [Data]
    }

    private struct Receipt {
        var content: Data
        var searchable: String?
        var instant: Double?
        var peer: String?

        init(content: Data, searchable: String?, instant: Double?, peer: String?) {
            (self.content, self.searchable, self.instant, self.peer) = (content, searchable, instant, peer)
        }

        init(_ row: ChatHistorySearchRow) throws {
            try self.init(content: (Data(row.content.utf8) as NSData).compressed(using: .lzfse) as Data,
                          searchable: row.searchable == row.content ? nil : row.searchable,
                          instant: row.instant?.timeIntervalSince1970, peer: row.peer)
        }

        func applied(to row: ChatHistorySearchRow) throws -> ChatHistorySearchRow {
            var row = row
            let bytes = try (content as NSData).decompressed(using: .lzfse) as Data
            guard let text = String(data: bytes, encoding: .utf8) else {
                throw CocoaError(.fileReadInapplicableStringEncoding)
            }
            row.content = text
            row.searchable = searchable ?? row.content
            row.instant = instant.map(Date.init(timeIntervalSince1970:))
            row.peer = peer
            return row
        }
    }

    private static let registry = Mutex([String: ChatHistoryIndex]())

    private let pending = Mutex<(paths: Set<URL>, worker: Task<Void, Never>?)>(([], nil))
    private let dataRoot: URL
    private let absorption = Mutex(())
    private let parsed = Mutex(0)
    private let storeError = Mutex<String?>(nil)
    private let database = Mutex<DatabaseQueue?>(nil)

    private init(dataRoot: URL) {
        self.dataRoot = dataRoot
    }

    private func key(_ file: URL) -> String {
        let path = file.standardizedFileURL.path
        guard let tail = NativeAgentWorkspaceRoot.relativePath(path, under: dataRoot.path), !tail.isEmpty else { return path }
        return tail
    }

    private static let projectionCurrent = """
        (length(f.lines) = 0 OR EXISTS (SELECT 1 FROM held WHERE path = f.path))
        AND NOT EXISTS (
            SELECT 1 FROM held h
            LEFT JOIN line l ON l.hash = h.hash
            LEFT JOIN receipt r ON r.hash = h.hash
            WHERE h.path = f.path AND (l.hash IS NULL OR l.projector != ?
                OR (lower(coalesce(l.role, '')) = 'tool' AND r.hash IS NULL))
        )
        """

    private func launchStamps(present: Set<String>) throws -> (current: [String: Stamp], missing: [String]) {
        try openDatabase().read { db in
            var stamps: [String: Stamp] = [:]
            var missing: [String] = []
            let rows = try Row.fetchCursor(db, sql: """
                SELECT p.path, f.inode, f.size, f.modified,
                       (length(f.lines) % 16 = 0 AND f.absorbed BETWEEN 0 AND f.size
                        AND f.terminated BETWEEN 0 AND length(f.lines) / 16
                        AND \(Self.projectionCurrent)) AS is_current
                FROM (SELECT path FROM file UNION SELECT path FROM held) p
                LEFT JOIN file f ON f.path = p.path
                """, arguments: [Self.projector])
            while let row = try rows.next() {
                let path: String = row["path"]
                if !present.contains(path) {
                    missing.append(path)
                } else if (row["is_current"] as Bool?) == true {
                    stamps[path] = Stamp(inode: UInt64(bitPattern: row["inode"]), size: row["size"], modified: row["modified"])
                }
            }
            return (stamps, missing)
        }
    }

    private static let reusableManifestSQL = """
        SELECT f.* FROM file f WHERE f.path = ? AND f.inode = ?
            AND (f.size < ? OR (f.size = ? AND f.modified = ? AND \(projectionCurrent)))
        """

    private func reusableManifest(_ path: String, stamp: Stamp) throws -> Manifest? {
        try openDatabase().read { db in
            let statement = try db.cachedStatement(sql: Self.reusableManifestSQL)
            guard let row = try Row.fetchOne(statement, arguments: [
                path, Int64(bitPattern: stamp.inode), stamp.size, stamp.size, stamp.modified, Self.projector])
            else { return nil }
            return Self.manifest(row)
        }
    }

    private static func manifest(_ file: Row) -> Manifest? {
        let packed: Data = file["lines"], size: Int = file["size"], absorbed: Int = file["absorbed"], terminated: Int = file["terminated"]
        guard packed.count % 16 == 0, 0 <= absorbed, absorbed <= size else { return nil }
        let lines = stride(from: packed.startIndex, to: packed.endIndex, by: 16).map { packed[$0..<$0 + 16] }
        guard 0 <= terminated, terminated <= lines.count else { return nil }
        return Manifest(stamp: Stamp(inode: UInt64(bitPattern: file["inode"]), size: size, modified: file["modified"]),
                        absorbed: absorbed, terminated: terminated, lines: lines)
    }

    private func known(_ hashes: [Data]) throws -> Set<Data> {
        try openDatabase().read { db in
            var found: Set<Data> = []
            for start in stride(from: 0, to: hashes.count, by: 256) {
                let batch = Array(hashes[start..<min(start + 256, hashes.count)])
                let marks = Array(repeating: "?", count: batch.count).joined(separator: ",")
                var arguments = StatementArguments(batch)
                arguments += [Self.projector]
                found.formUnion(try Data.fetchAll(db, sql: """
                    SELECT l.hash FROM line l LEFT JOIN receipt r ON r.hash = l.hash
                    WHERE l.hash IN (\(marks)) AND (lower(coalesce(l.role, '')) != 'tool' OR r.hash IS NOT NULL)
                    AND l.projector = ?
                    """, arguments: arguments))
            }
            return found
        }
    }

    private func parsedCount() -> Int {
        parsed.withLock { $0 }
    }


    private func store(path: String, manifest: Manifest?, projected new: [Data: ChatHistorySearchRow],
                       receipts newReceipts: [Data: Receipt]) throws {
        try openDatabase().write { db in
            let encoder = JSONEncoder()
            for (hash, row) in new {
                let content: String? = row.content == (row.isToolRow ? "" : row.rawContent ?? "") ? nil : row.content
                let attribution = try row.attribution.map { try encoder.encode($0) }
                try db.execute(sql: """
                    INSERT OR REPLACE INTO line (hash, valid, identity, role, run_id, message_id, timestamp,
                        raw_content, content, searchable, instant, author, route, peer, tool, display_prefix, shape,
                        projector, mechanical, attribution)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """, arguments: [hash, row.valid, row.identity == row.messageId ? nil : row.identity,
                                     row.role, row.runId, row.messageId, row.timestamp, row.rawContent, content,
                                     row.searchable == row.content ? nil : row.searchable,
                                     row.instant?.timeIntervalSince1970, row.author, row.route, row.peer,
                                     row.tool, row.displayPrefix, row.shape, Self.projector, row.mechanical, attribution])
            }
            for (hash, receipt) in newReceipts {
                try db.execute(sql: "INSERT OR REPLACE INTO receipt (hash, content, searchable, instant, peer) VALUES (?, ?, ?, ?, ?)",
                               arguments: [hash, receipt.content, receipt.searchable, receipt.instant, receipt.peer])
            }
            guard let manifest else {
                for hash in new.keys {
                    try db.execute(sql: "INSERT OR IGNORE INTO held(path, hash) VALUES (?, ?)", arguments: [path, hash])
                }
                return
            }
            let previous = Set(try Data.fetchAll(db, sql: "SELECT hash FROM held WHERE path = ?", arguments: [path]))
            try db.execute(sql: """
                INSERT OR REPLACE INTO file (path, inode, size, modified, absorbed, terminated, lines)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                """, arguments: [path, Int64(bitPattern: manifest.stamp.inode), manifest.stamp.size,
                                 manifest.stamp.modified, manifest.absorbed, manifest.terminated,
                                 manifest.lines.reduce(into: Data()) { $0.append($1) }])
            for hash in Set(manifest.lines).subtracting(previous) {
                try db.execute(sql: "INSERT INTO held(path, hash) VALUES (?, ?)", arguments: [path, hash])
            }
            for hash in previous.subtracting(manifest.lines) {
                try db.execute(sql: "DELETE FROM held WHERE path = ? AND hash = ?", arguments: [path, hash])
                try Self.reclaim(hash, db: db)
            }
        }
        parsed.withLock { $0 += new.count }
    }

    private func noteStoreError(_ error: Error) {
        storeError.withLock { $0 = error.localizedDescription }
        OrganPulse.record("history_index", .failed, note: "not durable: \(error.localizedDescription)")
    }

    private func openDatabase() throws -> DatabaseQueue {
        try database.withLock { cached in
            if let cached { return cached }
            let opened = try makeDatabase()
            cached = opened
            return opened
        }
    }

    private func makeDatabase() throws -> DatabaseQueue {
        let url = dataRoot.appendingPathComponent("chat/index/history.sqlite")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var configuration = Configuration()
        configuration.busyMode = .timeout(2)
        configuration.prepareDatabase { db in
            try db.execute(sql: "PRAGMA journal_mode = WAL")
            try db.execute(sql: "PRAGMA synchronous = NORMAL; PRAGMA temp_store = MEMORY")
        }
        let database = try DatabaseQueue(path: url.path, configuration: configuration)
        try database.write { db in
            let version = try Int.fetchOne(db, sql: "PRAGMA user_version") ?? 0
            guard version != Self.schema else { return }
            if version == 3 {
                try db.execute(sql: """
                    DROP TABLE held;
                    DROP TABLE file;
                    DROP TABLE receipt;
                    DROP TABLE line;
                    """)
            } else if version != 0 {
                throw ToolFailureError("History index schema \(version) is not current (\(Self.schema)).", effects: .none,
                    owner: url.path, instruction: "Rebuild this derived history index from the canonical transcripts.")
            }
            try db.execute(sql: """
                CREATE TABLE line (hash BLOB PRIMARY KEY, valid INTEGER NOT NULL, shape INTEGER NOT NULL, identity TEXT, role TEXT,
                    run_id TEXT, message_id TEXT, timestamp TEXT, raw_content TEXT, content TEXT,
                    searchable TEXT, instant REAL, author TEXT, route TEXT, peer TEXT, tool TEXT,
                    display_prefix TEXT NOT NULL, projector TEXT NOT NULL, mechanical INTEGER NOT NULL, attribution BLOB);
                CREATE TABLE receipt (hash BLOB PRIMARY KEY, content BLOB NOT NULL, searchable TEXT,
                    instant REAL, peer TEXT);
                CREATE TABLE file (path TEXT PRIMARY KEY, inode INTEGER NOT NULL, size INTEGER NOT NULL,
                    modified REAL NOT NULL, absorbed INTEGER NOT NULL, terminated INTEGER NOT NULL, lines BLOB NOT NULL);
                CREATE TABLE held (path TEXT NOT NULL, hash BLOB NOT NULL, PRIMARY KEY(path, hash));
                CREATE INDEX held_hash ON held(hash);
                """)
            try db.execute(sql: """
                PRAGMA user_version = \(Self.schema);
                """)
        }
        return database
    }

    private static func reclaim(_ hash: Data, db: Database) throws {
        try db.execute(sql: "DELETE FROM receipt WHERE hash = ? AND NOT EXISTS (SELECT 1 FROM held WHERE hash = ?)",
                       arguments: [hash, hash])
        try db.execute(sql: "DELETE FROM line WHERE hash = ? AND NOT EXISTS (SELECT 1 FROM held WHERE hash = ?)",
                       arguments: [hash, hash])
    }

    private func prune(_ missing: [String]) throws {
        try openDatabase().write { db in
            for path in missing {
                let hashes = try Data.fetchAll(db, sql: "SELECT hash FROM held WHERE path = ?", arguments: [path])
                try db.execute(sql: "DELETE FROM file WHERE path = ?", arguments: [path])
                try db.execute(sql: "DELETE FROM held WHERE path = ?", arguments: [path])
                for hash in hashes { try Self.reclaim(hash, db: db) }
            }
        }
    }
}
