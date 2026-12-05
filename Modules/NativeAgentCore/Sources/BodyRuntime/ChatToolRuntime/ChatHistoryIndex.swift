import CryptoKit
import Darwin
import Foundation
import GRDB
import Synchronization
import NativeAgentCore
import PersistenceCore
import SenseCore
import DeskCore
// Blueprint: | `ChatHistoryIndex.swift` | Content hashes deduplicate reads; SQLite owns cold rows and receipts. |

public final class ChatHistoryIndex: Sendable {
    /// Bump projection semantics only for row, redaction or provenance changes; unrelated builds must retain valid rows.
    static let projector = "history-projection-3"

    static let schema = 3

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
            do { try ensureAbsorbed(at: file, current: true) }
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

    public func absorbAll() async -> (files: Int, parsed: Int, seconds: Double) {
        let started = Date()
        let listed: [(String, URL)]
        do {
            listed = try ChatSessionRetention.transcriptFiles(
                dataRoot: dataRoot, archived: ChatSessionRetention.archivedTranscripts(dataRoot: dataRoot))
        } catch {
            OrganPulse.record("history_index", .failed, note: "transcripts unlisted: \(error.localizedDescription)")
            return (0, 0, 0)
        }
        let before = parsedCount()
        do {
            try pruneMissingFiles()
            for (_, file) in listed {
                try Task.checkCancellation()
                do { try ensureAbsorbed(at: file, current: true) }
                catch is CancellationError { throw CancellationError() }
                catch { noteStoreError(error) }
                await Task.yield()
            }
        } catch is CancellationError {
            return (listed.count, parsedCount() - before, Date().timeIntervalSince(started))
        } catch { noteStoreError(error) }
        let parsed = parsedCount() - before
        let seconds = Date().timeIntervalSince(started)
        let storeError = self.storeError.withLock { $0 }
        OrganPulse.record("history_index", found: parsed,
            note: "\(listed.count) transcripts, \(parsed) new lines, \(String(format: "%.1f", seconds)) s"
                + (storeError.map { "; not durable: \($0)" } ?? ""))
        return (listed.count, parsed, seconds)
    }


    /// Rhythm reads only timestamps and doors from the canonical index, never words. Content-addressed copies and repeated message ids contribute one
    /// observation.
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

    /// Do not initialize, migrate, or absorb history for these reads.
    func readExisting<T>(_ read: (Database) throws -> T) throws -> T? {
        let path = dataRoot.appendingPathComponent("chat/index/history.sqlite")
        guard FileManager.default.fileExists(atPath: path.path) else { return nil }
        var configuration = Configuration()
        configuration.readonly = true
        let database = try DatabaseQueue(path: path.path, configuration: configuration)
        return try database.read(read)
    }

    /// Preserve transcript file order; unavailable UTF-8 must throw instead of fabricating history.
    func rows(at file: URL, receipts: Bool) throws -> [ChatHistorySearchRow] {
        try absorption.withLock { _ in try materialize(absorbLines(at: file, current: true), receipts: receipts) }
    }

    private func ensureAbsorbed(at file: URL, current: Bool = true) throws {
        try absorption.withLock { _ in
            let path = key(file)
            let info = try statReadable(file)
            if try isCurrent(path, stamp: Stamp(info), current: current) { return }
            _ = try absorbLines(at: file, path: path, info: info, current: current)
        }
    }

    private func statReadable(_ file: URL) throws -> stat {
        var info = stat()
        guard unsafe stat(file.path, &info) == 0 else { throw CocoaError(.fileReadNoSuchFile) }
        // The index never answers for a transcript its reader may not open.
        guard access(file.path, R_OK) == 0 else { throw CocoaError(.fileReadNoPermission) }
        return info
    }

    private func absorbLines(at file: URL, current: Bool) throws -> [Data] {
        let path = key(file)
        let info = try statReadable(file)
        return try absorbLines(at: file, path: path, info: info, current: current)
    }

    private func absorbLines(at file: URL, path: String, info: stat, current: Bool) throws -> [Data] {
        let stamp = Stamp(info)
        let checked = try manifestWithCurrent(path, stamp: stamp, current: current)
        if let previous = checked.manifest, checked.isCurrent { return previous.lines }
        let previous = checked.manifest
        let older = try current && previous.map { try known($0.lines, current: true).count != Set($0.lines).count } == true
        if let previous, previous.stamp == stamp, !older { return previous.lines }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var openedInfo = info
        guard unsafe fstat(handle.fileDescriptor, &openedInfo) == 0 else { throw CocoaError(.fileReadUnknown) }
        return try absorb(handle, path: path, stamp: Stamp(openedInfo), previous: older ? nil : previous, current: current)
    }


    private func absorb(_ handle: FileHandle, path: String, stamp: Stamp, previous: Manifest?, current: Bool) throws -> [Data] {
        // Writers append or replace atomically (a new inode), so the same inode at no smaller size only grew past what was absorbed.
        let grew = previous.map { $0.stamp.inode == stamp.inode && stamp.size >= $0.stamp.size } ?? false
        let start = grew ? previous!.absorbed : 0
        try handle.seek(toOffset: UInt64(start))
        // Exactly the bytes the stamp describes: a later append shows as growth.
        let data = try handle.read(upToCount: max(0, stamp.size - start)) ?? Data()
        var lines = grew ? Array(previous!.lines.prefix(previous!.terminated)) : []
        var terminated = lines.count
        var absorbed = start
        var unseen: [(hash: Data, bytes: Data)] = []
        var cursor = 0
        let count = data.count
        let baseIndex = data.startIndex
        func take(_ bytes: Data) {
            let hash = Data(SHA256.hash(data: bytes).prefix(16))
            lines.append(hash)
            unseen.append((hash, bytes))
        }
        // Lines split as Swift strings split them: CR LF is one character, not a break.
        unsafe data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = unsafe raw.baseAddress, count > 0 else { return }
            var search = 0
            while search < count,
                  let found = unsafe memchr(base.advanced(by: search), 0x0A, count - search) {
                let newline = unsafe base.distance(to: UnsafeRawPointer(found))
                search = newline + 1
                if newline > cursor, unsafe raw[newline - 1] == 0x0D { continue }
                if newline > cursor {
                    take(data[(baseIndex + cursor)..<(baseIndex + newline)])
                    terminated += 1
                }
                cursor = search
                absorbed = start + cursor
            }
        }
        // An unfinished last line is read as it stands and read again once it grows.
        if cursor < count { take(data[(baseIndex + cursor)...]) }

        var known = try known(unseen.map(\.hash), current: current)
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
                let (row, receipt) = SwiftToolDispatcher.chatHistorySearchRow(line, catalog: catalog)
                projected[hash] = row
                if let receipt { receipts[hash] = try Receipt(receipt) }
            }
            // Commit each bounded batch. Cancellation preserves completed work; its path holds the hashes until the final manifest replaces them.
            try store(path: path, manifest: nil, projected: projected, receipts: receipts)
            known.formUnion(projected.keys)
        }
        let manifest = Manifest(stamp: stamp, absorbed: absorbed, terminated: terminated, lines: lines)
        try store(path: path, manifest: manifest, projected: [:], receipts: [:])
        return lines
    }

    private func materialize(_ lines: [Data], receipts: Bool) throws -> [ChatHistorySearchRow] {
        try openDatabase().read { db in
            var rows: [Data: ChatHistorySearchRow] = [:]
            for start in stride(from: 0, to: lines.count, by: 256) {
                let hashes = Array(lines[start..<min(start + 256, lines.count)])
                let marks = Array(repeating: "?", count: hashes.count).joined(separator: ",")
                let receiptColumns = receipts ? """
                    , r.content AS receipt_content, r.searchable AS receipt_searchable, r.instant AS receipt_instant, r.peer AS receipt_peer
                    """ : ""
                let join = receipts ? " LEFT JOIN receipt r ON r.hash = l.hash" : ""
                for line in try Row.fetchAll(db, sql: "SELECT l.*\(receiptColumns) FROM line l\(join) WHERE l.hash IN (\(marks))",
                                             arguments: StatementArguments(hashes)) {
                    let role: String? = line["role"], messageId: String? = line["message_id"], raw: String? = line["raw_content"]
                    let content: String = line["content"] ?? (role?.lowercased() == "tool" ? "" : raw ?? "")
                    let searchable: String = line["searchable"] ?? content
                    var row = ChatHistorySearchRow(valid: line["valid"], identity: line["identity"] ?? messageId ?? "",
                        role: role, runId: line["run_id"], messageId: messageId, timestamp: line["timestamp"], rawContent: raw,
                        content: content, searchable: searchable, folded: searchable.lowercased(),
                        instant: (line["instant"] as Double?).map(Date.init(timeIntervalSince1970:)),
                        author: line["author"], route: line["route"], peer: line["peer"], tool: line["tool"],
                        displayPrefix: line["display_prefix"], shape: line["shape"], mechanical: line["mechanical"])
                    if receipts, row.isToolRow {
                        guard let content: Data = line["receipt_content"] else { throw CocoaError(.fileReadCorruptFile) }
                        row = try Receipt(content: content, searchable: line["receipt_searchable"],
                                          instant: line["receipt_instant"], peer: line["receipt_peer"]).applied(to: row)
                    }
                    rows[line["hash"]] = row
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

    /// Keep receipt payloads compressed and lazy so ordinary history reads do not load tool evidence.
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
            row.folded = row.searchable.lowercased()
            row.instant = instant.map(Date.init(timeIntervalSince1970:))
            row.peer = peer
            return row
        }
    }

    private static let registry = Mutex([String: ChatHistoryIndex]())

    private let pending = Mutex<(paths: Set<URL>, worker: Task<Void, Never>?)>(([], nil))
    private let dataRoot: URL
    /// Serial absorption keeps one transcript's projection in flight, and a manifest/row read cannot race reference reclamation by another writer.
    private let absorption = Mutex(())
    private let parsed = Mutex(0)
    private let storeError = Mutex<String?>(nil)
    private let database = Mutex<DatabaseQueue?>(nil)

    private init(dataRoot: URL) {
        self.dataRoot = dataRoot
    }

    /// Paths inside the data root are kept relative, so a moved root keeps its index.
    private func key(_ file: URL) -> String {
        let path = file.standardizedFileURL.path
        guard let tail = NativeAgentWorkspaceRoot.relativePath(path, under: dataRoot.path), !tail.isEmpty else { return path }
        return tail
    }

    private func isCurrent(_ path: String, stamp: Stamp, current: Bool) throws -> Bool {
        try openDatabase().read { db in
            guard let row = try Row.fetchOne(
                db,
                sql: """
                    SELECT inode, size, modified, absorbed, terminated, length(lines) AS lines_len
                    FROM file WHERE path = ?
                    """,
                arguments: [path]
            ) else { return false }
            let size: Int = row["size"], absorbed: Int = row["absorbed"], terminated: Int = row["terminated"]
            let linesLength: Int = row["lines_len"]
            guard linesLength % 16 == 0, 0 <= absorbed, absorbed <= size,
                  0 <= terminated, terminated <= linesLength / 16 else { return false }
            let stored = Stamp(inode: UInt64(bitPattern: row["inode"]), size: size, modified: row["modified"])
            guard stored == stamp else { return false }
            return try Self.isHeldCurrent(db, path: path, linesLength: linesLength, current: current)
        }
    }

    private func manifestWithCurrent(_ path: String, stamp: Stamp, current: Bool) throws -> (manifest: Manifest?, isCurrent: Bool) {
        try openDatabase().read { db in
            guard let file = try Row.fetchOne(db, sql: "SELECT * FROM file WHERE path = ?", arguments: [path]),
                  let manifest = Self.manifest(file) else { return (nil, false) }
            guard manifest.stamp == stamp else { return (manifest, false) }
            let currentOK = try Self.isHeldCurrent(db, path: path, linesLength: manifest.lines.count * 16, current: current)
            return (manifest, currentOK)
        }
    }

    private static func isHeldCurrent(_ db: Database, path: String, linesLength: Int, current: Bool) throws -> Bool {
        guard current else { return true }
        return try Bool.fetchOne(
            db,
            sql: """
                SELECT (
                    (? = 0 OR EXISTS (SELECT 1 FROM held WHERE path = ?))
                    AND NOT EXISTS (
                        SELECT 1 FROM held h
                        LEFT JOIN line l ON l.hash = h.hash
                        LEFT JOIN receipt r ON r.hash = h.hash
                        WHERE h.path = ?
                          AND (l.hash IS NULL OR l.projector != ?
                               OR (lower(coalesce(l.role, '')) = 'tool' AND r.hash IS NULL))
                    )
                )
                """,
            arguments: [linesLength, path, path, Self.projector]
        ) ?? false
    }

    private static func manifest(_ file: Row) -> Manifest? {
        let packed: Data = file["lines"], size: Int = file["size"], absorbed: Int = file["absorbed"], terminated: Int = file["terminated"]
        guard packed.count % 16 == 0, 0 <= absorbed, absorbed <= size else { return nil }
        let lines = stride(from: 0, to: packed.count, by: 16).map { packed.subdata(in: $0..<$0 + 16) }
        guard 0 <= terminated, terminated <= lines.count else { return nil }
        return Manifest(stamp: Stamp(inode: UInt64(bitPattern: file["inode"]), size: size, modified: file["modified"]),
                        absorbed: absorbed, terminated: terminated, lines: lines)
    }

    private func known(_ hashes: [Data], current: Bool) throws -> Set<Data> {
        try openDatabase().read { db in
            var found: Set<Data> = []
            for start in stride(from: 0, to: hashes.count, by: 256) {
                let batch = Array(hashes[start..<min(start + 256, hashes.count)])
                let marks = Array(repeating: "?", count: batch.count).joined(separator: ",")
                var arguments = StatementArguments(batch)
                if current { arguments += [Self.projector] }
                found.formUnion(try Data.fetchAll(db, sql: """
                    SELECT l.hash FROM line l LEFT JOIN receipt r ON r.hash = l.hash
                    WHERE l.hash IN (\(marks)) AND (lower(coalesce(l.role, '')) != 'tool' OR r.hash IS NOT NULL)
                    \(current ? "AND l.projector = ?" : "")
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
            for (hash, row) in new {
                let content: String? = row.content == (row.isToolRow ? "" : row.rawContent ?? "") ? nil : row.content
                try db.execute(sql: """
                    INSERT OR REPLACE INTO line (hash, valid, identity, role, run_id, message_id, timestamp,
                        raw_content, content, searchable, instant, author, route, peer, tool, display_prefix, shape,
                        projector, mechanical)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """, arguments: [hash, row.valid, row.identity == row.messageId ? nil : row.identity,
                                     row.role, row.runId, row.messageId, row.timestamp, row.rawContent, content,
                                     row.searchable == row.content ? nil : row.searchable,
                                     row.instant?.timeIntervalSince1970, row.author, row.route, row.peer,
                                     row.tool, row.displayPrefix, row.shape, Self.projector, row.mechanical])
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
            guard version == 0 else {
                throw ToolFailureError("History index schema \(version) is not current (\(Self.schema)).", effects: .none,
                    owner: url.path, instruction: "Rebuild this derived history index from the canonical transcripts.")
            }
                try db.execute(sql: """
                    CREATE TABLE line (hash BLOB PRIMARY KEY, valid INTEGER NOT NULL, shape INTEGER NOT NULL, identity TEXT, role TEXT,
                        run_id TEXT, message_id TEXT, timestamp TEXT, raw_content TEXT, content TEXT,
                        searchable TEXT, instant REAL, author TEXT, route TEXT, peer TEXT, tool TEXT,
                        display_prefix TEXT NOT NULL, projector TEXT NOT NULL, mechanical INTEGER NOT NULL);
                    CREATE TABLE receipt (hash BLOB PRIMARY KEY, content BLOB NOT NULL, searchable TEXT,
                        instant REAL, peer TEXT);
                    CREATE TABLE file (path TEXT PRIMARY KEY, inode INTEGER NOT NULL, size INTEGER NOT NULL,
                        modified REAL NOT NULL, absorbed INTEGER NOT NULL, terminated INTEGER NOT NULL, lines BLOB NOT NULL);
                    """)
            try db.execute(sql: """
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

    /// Manifest checks must not load row or receipt bodies.
    private func pruneMissingFiles() throws {
        try absorption.withLock { _ in
            try openDatabase().write { db in
                for path in try String.fetchAll(db, sql: "SELECT path FROM file UNION SELECT path FROM held") {
                    let file = path.hasPrefix("/") ? path : dataRoot.appendingPathComponent(path).path
                    guard !FileManager.default.fileExists(atPath: file) else { continue }
                    let hashes = try Data.fetchAll(db, sql: "SELECT hash FROM held WHERE path = ?", arguments: [path])
                    try db.execute(sql: "DELETE FROM file WHERE path = ?", arguments: [path])
                    try db.execute(sql: "DELETE FROM held WHERE path = ?", arguments: [path])
                    for hash in hashes { try Self.reclaim(hash, db: db) }
                }
            }
        }
    }
}
