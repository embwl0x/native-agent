import Foundation
import GRDB
import NativeAgentCore
// Blueprint: | `ExperienceStore+Detail.swift` | `ExperienceStore`: ordered detail writes, checked durable flush and retained attention provenance |

/// The record has two grains in one store. An experience is a happening in the agent's life, kept by the law in `ExperienceStore`. A detail is what the body
/// noticed while it ran: written once and read by subject, kind or time. Attention membership is retained; other details have `detailHorizon`.
extension ExperienceStore {
    public struct Detail: Sendable, Equatable {
        public let seq: Int64
        /// The owner that wrote it ("trace", "trust", "body", ...); each owner reads its own, so another owner's detail is never misread.
        public let source: String
        public let at: Date
        /// The experience it is about (a turn's id is its heard experience's id), or empty when it is about none.
        public let subject: String
        public let kind: String
        public let row: Data
        public let once: String?

        public init(source: String, at: Date, subject: String, kind: String, row: Data, once: String? = nil) {
            (self.seq, self.source, self.at, self.subject, self.kind, self.row, self.once) = (0, source, at, subject, kind, row, once)
        }

        init(row: Row) {
            seq = row["seq"]
            source = row["source"]
            at = Date(timeIntervalSince1970: row["at"] as Double)
            subject = row["subject"]
            kind = row["kind"]
            self.row = Data((row["row"] as String).utf8)
            once = row["once"]
        }
    }

    public struct DetailQuery: Sendable {
        public var sources: [String]?
        public var subjects: [String]?
        public var subjectPrefix: String?
        public var kinds: [String]?
        public var kindContains: String?
        public var from: Date?
        public var through: Date?
        public var after: Int64?
        public var before: Int64?
        public var limit: Int?
        public var newestFirst: Bool
        /// Each `holding` path holds exactly that JSON (`"\"end\""`, `"false"`), each `lacking` path is absent and each `bearing` path holds text.
        public var holding: [String: String] = [:]
        public var conversation: String?
        public var closingDispatchIDs: Set<String>?
        /// Only `tool.dispatch` details whose receipt names this action, found through their index rather than read row by row.
        public var dispatchAction: String?
        public var lacking: [String] = []
        public var bearing: [String] = []

        public init(sources: [String]? = nil, subjects: [String]? = nil, kinds: [String]? = nil, from: Date? = nil, through: Date? = nil,
                    after: Int64? = nil, before: Int64? = nil, limit: Int? = nil, newestFirst: Bool = false, subjectPrefix: String? = nil) {
            (self.sources, self.subjects, self.kinds, self.from, self.through, self.after) = (sources, subjects, kinds, from, through, after)
            (self.before, self.limit, self.newestFirst) = (before, limit, newestFirst)
            self.subjectPrefix = subjectPrefix
        }
    }

    public enum DetailError: Error, LocalizedError {
        case tooLarge(String, Int)
        case missingTransactionResult
        case unreadableFullSync
        case fullSyncCleanup(committed: Bool, transaction: String?, cleanup: String)
        public var errorDescription: String? {
            switch self {
            case .tooLarge(let kind, let bytes):
                "A \(kind) detail of \(bytes) bytes is not a detail; its owner keeps the substance and the detail points to it."
            case .missingTransactionResult: "The detail transaction returned without its result."
            case .unreadableFullSync: "SQLite did not return its fullfsync setting; the durable detail write did not run."
            case .fullSyncCleanup(let committed, let transaction, let cleanup):
                "The detail transaction \(committed ? "committed" : "did not commit"); fullfsync restoration failed: \(cleanup)."
                    + (transaction.map { " Transaction failure: " + $0 } ?? "")
            }
        }
    }

    public static let detailHorizon: TimeInterval = 7 * 86_400
    /// The largest row any writer may build: a model call's trace (FeedPolicy.traceMaximumBytes).
    public static let maxRowBytes = 8 << 20

    private static func isLLMCall(_ detail: Detail) -> Bool {
        detail.source == TurnTracePersistLane.source && detail.kind == "llm.call"
    }

    /// Write details in one transaction, in order. Returns each one's sequence, or nil for a repeat of a `once` key. A `durable` write is flushed
    /// through the drive's cache (F_FULLFSYNC) before it returns, for a detail something else will be removed on the strength of.
    @discardableResult
    public func note(_ details: [Detail], durable: Bool = false) throws -> [Int64?] {
        guard !details.isEmpty else { return [] }
        for detail in details where detail.row.count > Self.maxRowBytes { throw DetailError.tooLarge(detail.kind, detail.row.count) }
        let written = try write(
            durable: durable,
            changesExperiences: false,
            changesLLMCalls: { sequences in
                zip(details, sequences).contains { $1 != nil && Self.isLLMCall($0) }
            }
        ) { db in try details.map { try Self.insert($0, db) } }
        try forgetPastHorizon()
        return written
    }

    /// Write one detail unless the details its owner already wrote about its subject say it is not needed; the read and the write are one
    /// transaction.
    @discardableResult
    public func note(_ detail: Detail, durable: Bool = false, unless already: @Sendable ([Detail]) throws -> Bool) throws -> Bool {
        guard detail.row.count <= Self.maxRowBytes else { throw DetailError.tooLarge(detail.kind, detail.row.count) }
        let wrote = try write(
            durable: durable,
            changesExperiences: false,
            changesLLMCalls: { $0 && Self.isLLMCall(detail) }
        ) { db -> Bool in
            let existing = try Row.fetchAll(db, sql: "SELECT \(Self.detailColumns) FROM detail WHERE subject = ? AND source = ? ORDER BY seq",
                                            arguments: [detail.subject, detail.source]).map(Detail.init(row:))
            guard try !already(existing) else { return false }
            return try Self.insert(detail, db) != nil
        }
        if wrote { try forgetPastHorizon() }
        return wrote
    }

    /// Write one detail unless the latest its owner already wrote of that kind about its subject says it is not needed; the read and
    /// the write are one transaction.
    @discardableResult
    public func note(_ detail: Detail, durable: Bool = false, unlessLatest already: @Sendable (Detail?) throws -> Bool) throws -> Bool {
        guard detail.row.count <= Self.maxRowBytes else { throw DetailError.tooLarge(detail.kind, detail.row.count) }
        let wrote = try write(
            durable: durable,
            changesExperiences: false,
            changesLLMCalls: { $0 && Self.isLLMCall(detail) }
        ) { db -> Bool in
            let latest = try Row.fetchOne(
                db,
                sql: "SELECT \(Self.detailColumns) FROM detail WHERE subject = ? AND source = ? AND kind = ? ORDER BY seq DESC LIMIT 1",
                arguments: [detail.subject, detail.source, detail.kind]
            ).map(Detail.init(row:))
            guard try !already(latest) else { return false }
            return try Self.insert(detail, db) != nil
        }
        if wrote { try forgetPastHorizon() }
        return wrote
    }

    /// One transaction; a durable one also syncs through the drive's cache, which SQLite's ordinary sync on macOS does not.
    /// The store's one write door: only its own database failure opens the gap, in order with the commits that close it.
    func write<T>(
        durable: Bool = false,
        changesExperiences: Bool = true,
        changesLLMCalls: ((T) -> Bool)? = nil,
        affectedBirthKinds: ((T) -> Set<Experience.Kind>?)? = nil,
        _ body: (Database) throws -> T
    ) throws -> T {
        do {
            return try committedWrite(
                durable: durable,
                changesExperiences: changesExperiences,
                changesLLMCalls: changesLLMCalls,
                affectedBirthKinds: affectedBirthKinds,
                body
            )
        } catch let error as DatabaseError { failed(error); throw error }
    }

    private func committedWrite<T>(
        durable: Bool,
        changesExperiences: Bool,
        changesLLMCalls: ((T) -> Bool)?,
        affectedBirthKinds: ((T) -> Set<Experience.Kind>?)?,
        _ body: (Database) throws -> T
    ) throws -> T {
        let pool = try database()
        let poolID = ObjectIdentifier(pool)
        var committed = false
        var completedCleanly = false
        var preStamps: ProjectionStamps?
        var postStamps: ProjectionStamps?
        var dataVersionBefore: Int64?
        var dataVersionAfter: Int64?
        var evictBirthKinds: Set<Experience.Kind>?
        var didChangeLLMCalls = false
        defer {
            if completedCleanly && committed {
                finishCommittedWrite(
                    poolID: poolID,
                    changesExperiences: changesExperiences,
                    changesLLMCalls: didChangeLLMCalls,
                    evictBirthKinds: evictBirthKinds,
                    preStamps: preStamps,
                    postStamps: postStamps,
                    dataVersionBefore: dataVersionBefore,
                    dataVersionAfter: dataVersionAfter
                )
            } else if committed {
                invalidateExperienceState()
                self.committed()
            } else {
                invalidateExperienceState()
            }
        }
        let result: T = try pool.writeWithoutTransaction { db in
            var originalFullSync: Int?
            if durable {
                guard let original = try Int.fetchOne(db, sql: "PRAGMA fullfsync"), original == 0 || original == 1 else {
                    throw DetailError.unreadableFullSync
                }
                originalFullSync = original
                if original == 0 { try db.execute(sql: "PRAGMA fullfsync = ON") }
            }
            var outcome: Result<T, Error>?
            do {
                try db.inTransaction(.immediate) {
                    preStamps = Self.projectionStamps(at: path)
                    dataVersionBefore = try Int64.fetchOne(db, sql: "PRAGMA data_version")
                    outcome = .success(try body(db))
                    return .commit
                }
                committed = true
            } catch { outcome = .failure(error) }
            if let originalFullSync, originalFullSync == 0 {
                do { try db.execute(sql: "PRAGMA fullfsync = OFF") } catch {
                    let transaction: String?
                    if let outcome, case .failure(let failure) = outcome { transaction = failure.localizedDescription } else { transaction = nil }
                    throw DetailError.fullSyncCleanup(committed: committed, transaction: transaction, cleanup: error.localizedDescription)
                }
            }
            if committed {
                postStamps = Self.projectionStamps(at: path)
                dataVersionAfter = try Int64.fetchOne(db, sql: "PRAGMA data_version")
            }
            guard let outcome else { throw DetailError.missingTransactionResult }
            return try outcome.get()
        }
        if changesExperiences {
            evictBirthKinds = affectedBirthKinds?(result)
        } else {
            evictBirthKinds = []
        }
        didChangeLLMCalls = changesLLMCalls?(result) ?? false
        completedCleanly = true
        return result
    }

    public func details(_ query: DetailQuery) throws -> [Detail] {
        if query.sources?.isEmpty == true || query.subjects?.isEmpty == true || query.kinds?.isEmpty == true { return [] }
        return try database().read { try Self.selectDetails(query, in: $0).items }
    }

    /// A history page and its full match count share the store's read-only snapshot; reading never trims retained rows.
    public func recordedDetails(_ query: DetailQuery) throws -> (total: Int, items: [Detail]) {
        try readRecorded { try Self.selectDetails(query, in: $0, counting: true) }
    }

    package nonisolated func recordedDispatchOutcomes(turnID: String) throws -> [String] {
        let status = "(row ->> '$.payload.status')"
        let detail = """
            CASE \(status) WHEN 'failed' THEN coalesce(row ->> '$.payload.receipt.errorDetail', row ->> '$.payload.errorDetail')
            ELSE row ->> '$.payload.receipt.outcomeDetail' END
            """
        return try readRecorded { db in
            try String.fetchAll(db, sql: """
                SELECT \(Self.dispatchedAction) || ': ' || \(status) || coalesce(', ' || (\(detail)), '') FROM detail
                WHERE source = ? AND subject = ? AND \(Self.closingDispatch)
                    AND length(\(Self.dispatchedAction)) > 0 AND \(status) IN ('ok', 'failed')
                GROUP BY 1 ORDER BY min(seq) LIMIT 8
                """, arguments: [TurnTracePersistLane.source, turnID])
        }
    }

    /// The distinct strings one JSON path holds across the committed details a query matches. SQLite answers from the rows; none is decoded
    /// here. A store not yet written holds none, and reading never initializes it.
    public nonisolated func recordedDetailValues(_ query: DetailQuery, at value: String) throws -> [String] {
        guard let found = try Self.conditions(query) else { return [] }
        var clauses = found.clauses, arguments = found.arguments
        clauses.append("json_type(row, ?) = 'text'")
        arguments += [value]
        let sql = "SELECT DISTINCT json_extract(row, ?) FROM detail WHERE " + clauses.joined(separator: " AND ")
        do { return try readRecorded { try String.fetchAll($0, sql: sql, arguments: StatementArguments([value]) + arguments) } }
        catch CocoaError.fileReadNoSuchFile { return [] }
    }

    /// A query's conditions and their arguments; nil when an empty list in it matches nothing.
    private static func conditions(_ query: DetailQuery) throws -> (clauses: [String], arguments: StatementArguments)? {
        var clauses: [String] = [], arguments = StatementArguments()
        if let ids = query.closingDispatchIDs {
            guard !ids.isEmpty else { return nil }
            clauses.append("\(closingDispatch) AND \(receiptID) IN (SELECT value FROM json_each(?))")
            arguments += [String(decoding: try JSONEncoder().encode(ids), as: UTF8.self)]
        }
        if let action = query.dispatchAction {
            clauses.append("kind = 'tool.dispatch' AND \(dispatchedAction) = ?")
            arguments += [action]
        }
        if let sources = query.sources {
            guard !sources.isEmpty else { return nil }
            clauses.append("source IN (" + Array(repeating: "?", count: sources.count).joined(separator: ",") + ")")
            arguments += StatementArguments(sources)
        }
        if let subjects = query.subjects {
            guard !subjects.isEmpty else { return nil }
            clauses.append("subject IN (" + Array(repeating: "?", count: subjects.count).joined(separator: ",") + ")")
            arguments += StatementArguments(subjects)
        }
        if let kinds = query.kinds {
            guard !kinds.isEmpty else { return nil }
            clauses.append("kind IN (" + Array(repeating: "?", count: kinds.count).joined(separator: ",") + ")")
            arguments += StatementArguments(kinds)
        }
        if let prefix = query.subjectPrefix {
            clauses.append("substr(subject, 1, length(?)) = ?")
            arguments += [prefix, prefix]
        }
        if let part = query.kindContains { clauses.append("instr(lower(kind), ?) > 0"); arguments += [part] }
        if let from = query.from { clauses.append("at >= ?"); arguments += [from.timeIntervalSince1970] }
        if let through = query.through { clauses.append("at <= ?"); arguments += [through.timeIntervalSince1970] }
        if let after = query.after { clauses.append("seq > ?"); arguments += [after] }
        if let before = query.before { clauses.append("seq < ?"); arguments += [before] }
        for (key, json) in query.holding.sorted(by: { $0.key < $1.key }) {
            clauses.append("(row -> ?) = ?")
            arguments += [key, json]
        }
        if let conversation = query.conversation {
            clauses.append("""
                CASE WHEN json_valid(row, 5) THEN json_extract(row,
                    CASE WHEN source = 'trust' AND kind = 'consent' THEN '$.origin.session_id' ELSE '$.sessionId' END)
                END = ?
                """)
            arguments += [conversation]
        }
        for key in query.lacking {
            clauses.append("json_type(row, ?) IS NULL")
            arguments += [key]
        }
        for key in query.bearing {
            clauses.append("json_type(row, ?) = 'text'")
            arguments += [key]
        }
        return (clauses, arguments)
    }

    private static func selectDetails(_ query: DetailQuery, in db: Database,
                                      counting: Bool = false) throws -> (total: Int, items: [Detail]) {
        guard let found = try conditions(query) else { return (0, []) }
        let clauses = found.clauses, arguments = found.arguments
        let matching = clauses.isEmpty ? "" : " WHERE " + clauses.joined(separator: " AND ")
        let total: Int
        if counting {
            guard let count = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM detail" + matching, arguments: arguments) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            total = count
        } else { total = 0 }
        var sql = "SELECT \(detailColumns) FROM detail" + matching
        sql += query.newestFirst ? " ORDER BY seq DESC" : " ORDER BY seq"
        if let limit = query.limit { sql += " LIMIT \(max(0, limit))" }
        let items = try Row.fetchAll(db, sql: sql, arguments: arguments).map(Detail.init(row:))
        return (counting ? total : items.count, items)
    }

    public func lastDetailSeq() throws -> Int64? {
        try database().read { try Int64.fetchOne($0, sql: "SELECT MAX(seq) FROM detail") }
    }

    func thinkingDetails(
        from weekStart: Date,
        through now: Date,
        after: Int64?
    ) throws -> (details: [Detail], maxDetailSeq: Int64, hasFuture: Bool, watermark: ThinkingWatermark?) {
        let pool = try database()
        let generationBefore = llmCallGeneration
        let preStamps = Self.projectionStamps(at: path)
        let query = DetailQuery(
            sources: [TurnTracePersistLane.source],
            kinds: ["llm.call"],
            from: weekStart,
            through: now,
            after: after
        )
        let (items, maxDetailSeq, hasFuture) = try pool.read { db -> ([Detail], Int64, Bool) in
            let items = try Self.selectDetails(query, in: db).items
            let maxSeq = try Int64.fetchOne(db, sql: "SELECT COALESCE(MAX(seq), 0) FROM detail") ?? 0
            let hasFuture = try Int.fetchOne(
                db,
                sql: "SELECT 1 FROM detail WHERE source = ? AND kind = ? AND at > ? LIMIT 1",
                arguments: [TurnTracePersistLane.source, "llm.call", now.timeIntervalSince1970]
            ) != nil
            return (items, maxSeq, hasFuture)
        }
        let watermark = recordThinkingWatermark(pool: pool, generationBefore: generationBefore, preStamps: preStamps)
        return (items, maxDetailSeq, hasFuture, watermark)
    }

    static func insert(_ detail: Detail, _ db: Database) throws -> Int64? {
        if let once = detail.once,
           try Int64.fetchOne(db, sql: "SELECT seq FROM detail WHERE once = ?", arguments: [once]) != nil { return nil }
        let retained = detail.source == Attention.detailSource && retainedAttentionKinds.contains(detail.kind)
        let payload = retained ? "?" : "jsonb(?)"
        try db.execute(sql: "INSERT INTO detail (source, at, subject, kind, row, once) VALUES (?, ?, ?, ?, \(payload), ?)",
                       arguments: [detail.source, detail.at.timeIntervalSince1970, detail.subject, detail.kind,
                                   String(decoding: detail.row, as: UTF8.self), detail.once])
        return db.changesCount == 0 ? nil : db.lastInsertedRowID
    }

    /// Detail retention preserves attention's outstanding membership and consumption boundaries.
    private func forgetPastHorizon() throws {
        let now = Date()
        guard now.timeIntervalSince(detailsForgottenAt) >= 6 * 3_600 else { return }
        _ = try write(changesExperiences: false, changesLLMCalls: { _ in true }) { db in
            let marks = Self.retainedAttentionKinds.map { _ in "?" }.joined(separator: ",")
            var arguments: StatementArguments = [now.addingTimeInterval(-Self.detailHorizon).timeIntervalSince1970, Attention.detailSource]
            arguments += StatementArguments(Self.retainedAttentionKinds)
            try db.execute(sql: "DELETE FROM detail WHERE at < ? AND NOT (source = ? AND kind IN (\(marks)))", arguments: arguments)
        }
        detailsForgottenAt = now
        try compactWhenMostlyFree()
    }

    /// Forgetting frees pages inside the file, not on disk. Once more than a quarter of the record is free pages, one VACUUM gives them
    /// back; in steady state each prune's pages are reused by the next week's details and this does nothing. The copy VACUUM makes goes to
    /// a temp file, not memory: the record is hundreds of megabytes.
    private func compactWhenMostlyFree() throws {
        try database().writeWithoutTransaction { db in
            guard let free = try Int.fetchOne(db, sql: "PRAGMA freelist_count"),
                  let pages = try Int.fetchOne(db, sql: "PRAGMA page_count"), free * 4 > pages else { return }
            try db.execute(sql: "PRAGMA temp_store = FILE")
            defer { try? db.execute(sql: "PRAGMA temp_store = MEMORY") }
            try db.execute(sql: "VACUUM")
        }
    }

    private static let retainedAttentionKinds = [Attention.weighKind, Attention.igniteKind, Attention.restoreKind,
                                                 Attention.batchKind, Attention.batchEndKind, Attention.nightKind]
    static let detailColumns = "seq, source, at, subject, kind, CASE typeof(row) WHEN 'blob' THEN json(row) ELSE row END AS row, once"
    // Rows are JSON text or JSONB; flag 5 accepts either.
    private static let closingDispatch = "kind = 'tool.dispatch' AND CASE WHEN json_valid(row, 5) THEN row ->> '$.payload.phase' END = 'end'"
    private static let receiptID = "(row ->> '$.payload.receipt.id')"
    private static let dispatchedAction = "(CASE WHEN json_valid(row, 5) THEN row ->> '$.payload.receipt.action' END)"

    static let detailSchema = """
        CREATE TABLE IF NOT EXISTS detail (seq INTEGER PRIMARY KEY AUTOINCREMENT, source TEXT NOT NULL, at REAL NOT NULL,
                                           subject TEXT NOT NULL, kind TEXT NOT NULL, row TEXT NOT NULL, once TEXT);
        CREATE INDEX IF NOT EXISTS detail_source_at ON detail(source, at);
        CREATE INDEX IF NOT EXISTS detail_subject ON detail(subject, seq);
        CREATE INDEX IF NOT EXISTS detail_kind_at ON detail(kind, at);
        CREATE INDEX IF NOT EXISTS detail_kind_seq ON detail(kind, seq);
        CREATE INDEX IF NOT EXISTS detail_source_kind_subject_seq ON detail(source, kind, subject, seq);
        CREATE INDEX IF NOT EXISTS detail_closing_receipt ON detail(\(receiptID), at) WHERE \(closingDispatch);
        CREATE INDEX IF NOT EXISTS detail_dispatch_action ON detail(\(dispatchedAction), seq) WHERE kind = 'tool.dispatch';
        CREATE INDEX IF NOT EXISTS detail_at ON detail(at);
        CREATE UNIQUE INDEX IF NOT EXISTS detail_once ON detail(once) WHERE once IS NOT NULL;
        CREATE INDEX IF NOT EXISTS experience_kind_at ON experience(kind, at);
        CREATE INDEX IF NOT EXISTS experience_open_domain ON experience(
            CASE WHEN json_valid(born) THEN json_extract(born, '$.outcome.domain') END
        ) WHERE open;
        """
}
