import DeskCore
import Foundation
import GRDB
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import Synchronization
// Blueprint: | `ChatHistoryIndex+Store.swift` | `chat/index/history.sqlite`, derived from the transcripts: which rows each file holds and where they end, exchange membership, visible words, file references and receipts, and what was said filed under its words. One transcript's new rows, those its new notes changed, receipts, places and revision land in one commit, together with the lines search holds in memory. When the projector, the word rules or the tables changed, or the file is damaged, it is built again from the transcripts and says so |

extension ChatHistoryIndex {
    private static let projector = "history-projection-9"

    private static let tables = """
        CREATE TABLE line (number INTEGER PRIMARY KEY AUTOINCREMENT, hash BLOB NOT NULL UNIQUE, valid INTEGER NOT NULL, shape INTEGER NOT NULL,
            said INTEGER NOT NULL, has_words INTEGER NOT NULL, mechanical INTEGER NOT NULL, role TEXT, room TEXT, revision TEXT, run_id TEXT, message_id TEXT, timestamp TEXT,
            instant REAL, source TEXT, author TEXT, route TEXT, peer TEXT, tool TEXT, attribution BLOB, cut INTEGER NOT NULL, lengths BLOB,
            display_prefix TEXT NOT NULL, identity TEXT, raw_content TEXT, content TEXT, searchable TEXT,
            visible TEXT, trace TEXT, act TEXT, whose BLOB, refs BLOB);
        CREATE TABLE receipt (line INTEGER PRIMARY KEY, instant REAL, peer TEXT, searchable TEXT, content BLOB NOT NULL);
        CREATE TABLE file (number INTEGER PRIMARY KEY, path TEXT NOT NULL UNIQUE, device INTEGER NOT NULL, inode INTEGER NOT NULL,
            size INTEGER NOT NULL, seconds INTEGER NOT NULL, nanoseconds INTEGER NOT NULL, change_seconds INTEGER NOT NULL,
            change_nanoseconds INTEGER NOT NULL);
        CREATE TABLE held (file INTEGER NOT NULL, ending INTEGER NOT NULL, noted INTEGER NOT NULL, line INTEGER, opening INTEGER, closing INTEGER,
            question TEXT, settled REAL, turn TEXT, received TEXT, clean INTEGER, PRIMARY KEY(file, ending)) WITHOUT ROWID;
        CREATE INDEX held_line ON held(line);
        CREATE INDEX held_opening ON held(file, opening);
        CREATE INDEX held_turn ON held(turn) WHERE turn IS NOT NULL;
        CREATE INDEX line_message ON line(message_id COLLATE NOCASE);
        CREATE TABLE word (number INTEGER PRIMARY KEY, word TEXT NOT NULL UNIQUE);
        CREATE TABLE posting (word INTEGER NOT NULL, block INTEGER NOT NULL, entries BLOB NOT NULL, PRIMARY KEY(word, block)) WITHOUT ROWID;
        """

    private static let law = Int32(truncatingIfNeeded: fnv1a64([projector, tables, HistoryPassages.rule].joined(separator: "\n")))

    func openDatabase() throws -> DatabasePool {
        try database.withLock { held in
            if let pool = held.pool { return pool }
            let opened = try makeDatabase(damaged: held.damaged)
            held = (opened, false)
            return opened
        }
    }

    static func isDamage(_ error: DatabaseError) -> Bool { [ResultCode.SQLITE_CORRUPT, .SQLITE_NOTADB].contains(error.resultCode) }

    func using<Value>(_ named: DatabasePool? = nil, _ use: (DatabasePool) throws -> Value) throws -> Value {
        let pool = try named ?? openDatabase()
        do { return try use(pool) }
        catch let error as DatabaseError where Self.isDamage(error) {
            let isStanding = database.withLock { held in
                guard held.pool === pool else { return false }
                held = (nil, true)
                return true
            }
            if isStanding {
                said.withLock { $0 = nil }
                Task.detached(priority: .utility) { [self] in
                    do { await repairHistory(try prepareLaunch()) } catch { noteStoreError(error) }
                }
            }
            throw error
        }
    }

    private func makeDatabase(damaged: Bool) throws -> DatabasePool {
        let url = dataRoot.appendingPathComponent("chat/index/history.sqlite")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var configuration = Configuration()
        configuration.busyMode = .timeout(2)
        configuration.prepareDatabase { try $0.execute(sql: "PRAGMA temp_store = MEMORY") }
        if FileManager.default.fileExists(atPath: url.path) {
            var cause = damaged ? "it was damaged" : "its rules changed"
            do {
                if !damaged {
                    let pool = try DatabasePool(path: url.path, configuration: configuration)
                    if try pool.read({ try Int32.fetchOne($0, sql: "PRAGMA user_version") }) == Self.law { return pool }
                    try pool.close()
                }
            } catch let error as DatabaseError where Self.isDamage(error) {
                cause = "it was damaged"
            }
            for suffix in ["", "-wal", "-shm"] where FileManager.default.fileExists(atPath: url.path + suffix) {
                try FileManager.default.removeItem(atPath: url.path + suffix)
            }
            nativeLog("The history index is built again from the transcripts: %@", cause)
            builtAgain.withLock { $0 = cause }
        }
        let pool = try DatabasePool(path: url.path, configuration: configuration)
        try pool.write { try $0.execute(sql: Self.tables + "\nPRAGMA user_version = \(Self.law);") }
        return pool
    }

    func savedStamps() throws -> [String: SnapshotTailOpLog.FileStamp] {
        try using { try $0.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM file").reduce(into: [:]) { $0[$1["path"] as String] = Self.stamp($1) }
        } }
    }

    func savedManifest(_ path: String, in pool: DatabasePool) throws -> Manifest? {
        try using(pool) { try $0.read { db in
            guard let file = try Row.fetchOne(db, sql: "SELECT * FROM file WHERE path = ?", arguments: [path]) else { return nil }
            let number: Int = file["number"]
            let rows = try Row.fetchAll(db, sql: "SELECT * FROM held WHERE file = ? ORDER BY ending", arguments: [number])
                .map { row in
                    let opening: Int? = row["opening"]
                    let link = opening.map { HistoryExchange.Link(opening: $0, closing: row["closing"], question: row["question"],
                        settled: row["settled"], turn: row["turn"], received: row["received"], clean: row["clean"]) }
                    return Manifest.Row(ending: row["ending"], noted: row["noted"], line: row["line"], link: link)
                }
            return Manifest(file: number, stamp: Self.stamp(file), rows: rows)
        } }
    }

    private static func stamp(_ file: Row) -> SnapshotTailOpLog.FileStamp {
        .present(device: file["device"], inode: UInt64(bitPattern: file["inode"]), size: file["size"], seconds: file["seconds"],
                 nanoseconds: file["nanoseconds"], changeSeconds: file["change_seconds"], changeNanoseconds: file["change_nanoseconds"])
    }

    func settle(_ path: String, _ transcript: StandingTranscript, after previous: Manifest?, in pool: DatabasePool) throws -> Manifest {
        let links = try HistoryExchange.links(in: transcript)
        var tally = Tally()
        let manifest = try commit(in: pool) { db in
            let file = try Self.save(path, transcript.stamp, in: db)
            let stood = previous.flatMap { $0.grew(into: transcript.stamp) ? $0.rows : nil } ?? []
            let held = Dictionary(uniqueKeysWithValues: stood.map { ($0.ending, $0) })
            func kept(_ line: StandingTranscript.Line) -> Manifest.Row? { held[line.end].flatMap { $0.noted == line.noted ? $0 : nil } }
            let standing = Set(transcript.lines.compactMap { kept($0)?.ending })
            if standing.isEmpty { try db.execute(sql: "DELETE FROM held WHERE file = ?", arguments: [file]) } else {
                let drop = try db.cachedStatement(sql: "DELETE FROM held WHERE file = ? AND ending = ?")
                for row in stood where !standing.contains(row.ending) { try drop.execute(arguments: [file, row.ending]) }
            }
            let known = try db.cachedStatement(sql: "SELECT number FROM line WHERE hash = ?")
            let hold = try db.cachedStatement(sql: """
                INSERT INTO held(file, ending, noted, line, opening, closing, question, settled, turn, received, clean)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(file, ending) DO UPDATE SET opening = excluded.opening, closing = excluded.closing, question = excluded.question,
                    settled = excluded.settled, turn = excluded.turn, received = excluded.received, clean = excluded.clean
                """)
            var catalog: [String: AppActionBinding]?, rows: [Manifest.Row] = [], unfiled: [(line: Int, words: HistoryPassages.Words)] = []
            for line in transcript.lines {
                let link = line.message.flatMap { links[$0.mark] }
                func member(_ number: Int?) throws {
                    try hold.execute(arguments: [file, line.end, line.noted, number, link?.opening, link?.closing,
                                                 link?.question, link?.settled, link?.turn, link?.received, link?.clean])
                    rows.append(.init(ending: line.end, noted: line.noted, line: number, link: link))
                }
                if let row = kept(line) {
                    if row.link == link { rows.append(row) }
                    else { try member(row.line) }
                    continue
                }
                try Task.checkCancellation()
                var number: Int?
                if line.fault?.kind != .empty {
                    let bytes = try transcript.written(line)
                    let hash = Self.hash(bytes)
                    tally.bytes += bytes.count
                    number = try Int.fetchOne(known, arguments: [hash])
                    if number == nil {
                        let bindings = try catalog ?? AppActions.policyCatalog(dataRoot: dataRoot, turn: nil)
                        if catalog == nil {
                            catalog = bindings
                            TurnTraceBus.fireFromContext(kind: "history.projection.catalog", payload: .object([
                                "bindings": .int(Int64(bindings.count)), "rows": .int(Int64(transcript.lines.count - standing.count))]), turn: nil)
                        }
                        let projected = try autoreleasepool { try Self.project(bytes, hash: hash, saved: line.row, catalog: bindings, in: db) }
                        number = projected.number
                        tally.rows += 1
                        if let words = projected.words {
                            tally.words += words.count
                            unfiled.append((projected.number, words))
                        }
                        if unfiled.count == 64 {
                            try Self.file(unfiled, in: db)
                            unfiled = []
                        }
                    }
                }
                try member(number)
            }
            try Self.file(unfiled, in: db)
            let manifest = Manifest(file: file, stamp: transcript.stamp, rows: rows)
            let released = try Self.release(Set(previous?.lines ?? []).subtracting(manifest.lines), in: db)
            return (manifest, released)
        }
        let read = tally
        self.tally.withLock { $0 = Tally(rows: $0.rows + read.rows, bytes: $0.bytes + read.bytes, words: $0.words + read.words) }
        return manifest
    }

    func prune(_ missing: [String]) throws {
        guard !missing.isEmpty else { return }
        try commit(in: openDatabase()) { db in
            var past: Set<Int> = []
            for path in missing {
                guard let file = try Int.fetchOne(db, sql: "SELECT number FROM file WHERE path = ?", arguments: [path]) else { continue }
                past.formUnion(try Int.fetchAll(db, sql: "SELECT line FROM held WHERE file = ? AND line IS NOT NULL", arguments: [file]))
                try db.execute(sql: "DELETE FROM held WHERE file = ?", arguments: [file])
                try db.execute(sql: "DELETE FROM file WHERE number = ?", arguments: [file])
            }
            return ((), try Self.release(past, in: db))
        }
    }

    private func commit<Result>(in pool: DatabasePool, _ change: (Database) throws -> (Result, released: [Int])) throws -> Result {
        try using(pool) { try $0.writeWithoutTransaction { db in
            try db.beginTransaction()
            do {
                let newest = try Int.fetchOne(db, sql: "SELECT max(number) FROM line") ?? 0
                let (result, released) = try change(db)
                let fresh = try SaidLines.lines(after: newest, in: db)
                try said.withLock { said in
                    try db.commit()
                    said?.letGo(released)
                    said?.admit(fresh)
                    if said?.isWorn == true { said = nil }
                }
                return result
            } catch {
                if db.isInsideTransaction { try? db.rollback() }
                throw error
            }
        } }
    }

    private static func save(_ path: String, _ stamp: SnapshotTailOpLog.FileStamp, in db: Database) throws -> Int {
        guard case .present(let device, let inode, let size, let seconds, let nanoseconds, let changeSeconds, let changeNanoseconds) = stamp
        else { throw CocoaError(.fileReadNoSuchFile) }
        guard let file = try Int.fetchOne(db, sql: """
            INSERT INTO file (path, device, inode, size, seconds, nanoseconds, change_seconds, change_nanoseconds)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(path) DO UPDATE SET device = excluded.device, inode = excluded.inode, size = excluded.size, seconds = excluded.seconds,
                nanoseconds = excluded.nanoseconds, change_seconds = excluded.change_seconds, change_nanoseconds = excluded.change_nanoseconds
            RETURNING number
            """, arguments: [path, device, Int64(bitPattern: inode), size, seconds, nanoseconds, changeSeconds, changeNanoseconds])
        else { throw CocoaError(.fileWriteUnknown) }
        return file
    }

    private static func project(_ bytes: Data, hash: Data, saved: HistoryChatMessage?, catalog: [String: AppActionBinding], in db: Database) throws
        -> (number: Int, words: HistoryPassages.Words?) {
        let (row, receipt) = String(data: bytes, encoding: .utf8).map { ToolDispatcher.chatHistorySearchRow($0, catalog: catalog) }
            ?? (ChatHistorySearchRow(valid: false, identity: "not UTF-8", content: "", searchable: "", displayPrefix: ""), nil)
        let words = receipt == nil && !row.isDamaged ? HistoryPassages.Words(row.searchable) : nil
        let content: String? = row.content == (row.isToolRow ? "" : row.rawContent ?? "") ? nil : row.content
        let searchable: String? = row.searchable == row.content ? nil : row.searchable, identity: String? = row.identity == row.messageId ? nil : row.identity
        let isSaid = !row.isToolRow || row.isDamaged, hasWords = !(receipt ?? row).content.isEmpty, instant = row.instant?.timeIntervalSince1970
        let run = saved.flatMap(SessionStrand.run)
        let revision: String?
        if let words = row.rawContent, row.role == "user" || row.role == "assistant" {
            let speech: [String?] = [row.messageId, run, row.timestamp, row.role, words]
            revision = SHA256Hex.of(try JSONEncoder().encode(speech))
        } else { revision = nil }
        let attribution: Data? = try row.attribution.map { try JSONEncoder().encode($0) }
        let refs = row.refs.isEmpty ? nil : try JSONEncoder().encode(row.refs)
        let whose = row.whose.isEmpty ? nil : try JSONEncoder().encode(row.whose)
        try db.cachedStatement(sql: """
            INSERT INTO line (hash, valid, shape, said, has_words, mechanical, role, room, revision, run_id, message_id, timestamp, instant, source, author, route,
                peer, tool, attribution, cut, lengths, display_prefix, identity, raw_content, content, searchable, visible, trace, act, whose, refs)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """).execute(arguments: [
                hash, row.valid, row.shape, isSaid, hasWords, row.mechanical, row.role, saved?.row.savedSession, revision, run, row.messageId, row.timestamp, instant,
                row.source, row.author, row.route, row.peer, row.tool, attribution, words?.cutsAWord ?? false, words.map { Self.packed($0.lengths) },
                row.displayPrefix, identity, row.rawContent, content, searchable, row.visible, row.trace, row.act, whose, refs])
        let number = Int(db.lastInsertedRowID)
        if let receipt {
            let searchable: String? = receipt.searchable == receipt.content ? nil : receipt.searchable
            let content = try (Data(receipt.content.utf8) as NSData).compressed(using: .lzfse) as Data
            try db.cachedStatement(sql: "INSERT INTO receipt (line, instant, peer, searchable, content) VALUES (?, ?, ?, ?, ?)").execute(arguments: [
                number, receipt.instant?.timeIntervalSince1970, receipt.peer, searchable, content])
        }
        return (number, words)
    }

    private static func release(_ lines: Set<Int>, in db: Database) throws -> [Int] {
        guard !lines.isEmpty else { return [] }
        let holds = try db.cachedStatement(sql: "SELECT EXISTS (SELECT 1 FROM held WHERE line = ?)")
        let said = try db.cachedStatement(sql: "SELECT coalesce(searchable, content, raw_content, '') FROM line WHERE number = ? AND lengths IS NOT NULL")
        let gone = try lines.filter { try Bool.fetchOne(holds, arguments: [$0]) == false }
        var filed: [(line: Int, words: HistoryPassages.Words)] = []
        for line in gone {
            try Task.checkCancellation()
            if let text = try String.fetchOne(said, arguments: [line]) { filed.append((line, HistoryPassages.Words(text))) }
            if filed.count == 64 {
                try unfile(filed, in: db)
                filed = []
            }
            try db.cachedStatement(sql: "DELETE FROM receipt WHERE line = ?").execute(arguments: [line])
            try db.cachedStatement(sql: "DELETE FROM line WHERE number = ?").execute(arguments: [line])
        }
        try unfile(filed, in: db)
        return Array(gone)
    }
}
