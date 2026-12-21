import Foundation
import NativeAgentShared
import GRDB
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ExperienceStore+Detail.swift` | Checked commits and unchanged reads, detail storage, exchange lookup keys, quiet maintenance, retained attention provenance and off-disk snapshots |

extension ExperienceStore {
    public struct Detail: Sendable, Equatable {
        public let seq: Int64
        public let source: String
        public let at: Date
        public let subject: String
        public let kind: String
        public let row: Data
        public let once: String?
        package var reviewAnchor: String { SHA256Hex.of(row) }

        public init(source: String, at: Date, subject: String, kind: String, row: Data, once: String? = nil) {
            (self.seq, self.source, self.at, self.subject, self.kind, self.row, self.once) = (0, source, at, subject, kind, row, once)
        }

        init(row: Row) {
            seq = row["seq"]
            source = row["source"]
            at = Date(timeIntervalSince1970: row["at"] as Double)
            subject = row["subject"]
            kind = row["kind"]
            self.row = Data(((row["row"] as String?) ?? "").utf8)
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
        public var offset: Int?
        public var byteBudget: Int?
        public var newestFirst: Bool
        public var holding: [String: String] = [:]
        public var conversation: String?
        var includeUnreadableScope = false
        public var closingDispatchIDs: Set<String>?
        var dispatchMessageIDs: Set<String>?
        public var dispatchAction: String?
        public var lacking: [String] = []
        public var bearing: [String] = []
        public var bearingObject: [String] = []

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
    public static let maxRowBytes = 8 << 20

    private static func isLLMCall(_ detail: Detail) -> Bool {
        detail.source == TurnTracePersistLane.source && detail.kind == "llm.call"
    }

    @discardableResult
    public func note(_ details: [Detail], durable: Bool = false) throws -> [Int64?] {
        guard !details.isEmpty else { return [] }
        for detail in details where detail.row.count > Self.maxRowBytes { throw DetailError.tooLarge(detail.kind, detail.row.count) }
        return try write(
            durable: durable,
            changesExperiences: false,
            changesLLMCalls: { sequences in
                zip(details, sequences).contains { $1 != nil && Self.isLLMCall($0) }
            }
        ) { db in try details.map { try Self.insert($0, db) } }
    }

    @discardableResult
    public func note(_ detail: Detail, durable: Bool = false, unless already: @Sendable ([Detail]) throws -> Bool) throws -> Bool {
        try noteGuarded(detail, durable: durable, unless: already) != nil
    }

    func noteGuarded(_ detail: Detail, durable: Bool, unless already: @Sendable ([Detail]) throws -> Bool) throws -> Int64? {
        guard detail.row.count <= Self.maxRowBytes else { throw DetailError.tooLarge(detail.kind, detail.row.count) }
        return try write(
            durable: durable,
            changesExperiences: false,
            changesLLMCalls: { $0 != nil && Self.isLLMCall(detail) }
        ) { db -> Int64? in
            let existing = try Row.fetchAll(db, sql: "SELECT \(Self.detailColumns) FROM detail WHERE subject = ? AND source = ? ORDER BY seq",
                                            arguments: [detail.subject, detail.source]).map(Detail.init(row:))
            guard try !already(existing) else { return nil }
            return try Self.insert(detail, db)
        }
    }

    @discardableResult
    public func note(_ detail: Detail, durable: Bool = false, unlessLatest already: @Sendable (Detail?) throws -> Bool) throws -> Bool {
        guard detail.row.count <= Self.maxRowBytes else { throw DetailError.tooLarge(detail.kind, detail.row.count) }
        return try write(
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
    }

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
        } catch let error as DatabaseError { failed(error.localizedDescription); throw error }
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
        var wroteRows = false
        var completedCleanly = false
        var preStamps: ProjectionStamps?
        var postStamps: ProjectionStamps?
        var dataVersionBefore: Int64?
        var dataVersionAfter: Int64?
        var evictBirthKinds: Set<Experience.Kind>? = []
        var didChangeLLMCalls = false
        var uncertain = false
        defer {
            if completedCleanly && committed {
                finishCommittedWrite(
                    poolID: poolID,
                    changesExperiences: changesExperiences && wroteRows,
                    changesLLMCalls: didChangeLLMCalls,
                    evictBirthKinds: evictBirthKinds,
                    preStamps: preStamps,
                    postStamps: postStamps,
                    dataVersionBefore: dataVersionBefore,
                    dataVersionAfter: dataVersionAfter
                )
            } else {
                invalidateExperienceState()
            }
            if committed && wroteRows { self.committed() }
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
            var cleanup: [String] = []
            do {
                try db.inTransaction(.immediate) {
                    preStamps = Self.projectionStamps(at: path)
                    dataVersionBefore = try Int64.fetchOne(db, sql: "PRAGMA data_version")
                    let changesBefore = db.totalChangesCount
                    outcome = .success(try body(db))
                    wroteRows = db.totalChangesCount != changesBefore
                    return .commit
                }
                committed = true
            } catch { outcome = .failure(error) }
            if let originalFullSync, originalFullSync == 0 {
                do { try db.execute(sql: "PRAGMA fullfsync = OFF") } catch {
                    guard committed else {
                        let transaction: String?
                        if let outcome, case .failure(let failure) = outcome { transaction = failure.localizedDescription } else { transaction = nil }
                        throw DetailError.fullSyncCleanup(committed: false, transaction: transaction, cleanup: error.localizedDescription)
                    }
                    cleanup.append("fullfsync restoration: " + error.localizedDescription)
                }
            }
            if committed {
                postStamps = Self.projectionStamps(at: path)
                do { dataVersionAfter = try Int64.fetchOne(db, sql: "PRAGMA data_version") }
                catch { cleanup.append("data_version: " + error.localizedDescription) }
            }
            if !cleanup.isEmpty { Self.log("experience write committed; its cleanup failed: %@", cleanup.joined(separator: "; ")) }
            uncertain = !cleanup.isEmpty
            guard let outcome else { throw DetailError.missingTransactionResult }
            return try outcome.get()
        }
        if changesExperiences && wroteRows { evictBirthKinds = affectedBirthKinds?(result) }
        didChangeLLMCalls = changesLLMCalls?(result) ?? false
        completedCleanly = !uncertain
        return result
    }

    public func details(_ query: DetailQuery) throws -> [Detail] {
        if query.sources?.isEmpty == true || query.subjects?.isEmpty == true || query.kinds?.isEmpty == true { return [] }
        return try database().read { try Self.selectDetails(query, in: $0).items }
    }

    func sameDetailWindow(_ query: DetailQuery, count: Int, lastSeq: Int64) throws -> Bool {
        guard query.limit == nil, query.offset == nil, query.byteBudget == nil,
              let found = try Self.conditions(query), !found.clauses.isEmpty else { return false }
        return try database().read { db in
            guard try !Self.hasUnreadableScope(query, in: db) else { return false }
            let sql = "SELECT COUNT(*) AS n, MAX(seq) AS lastSeq FROM detail WHERE " + found.clauses.joined(separator: " AND ")
            guard let row = try Row.fetchOne(db, sql: sql, arguments: found.arguments) else { return false }
            return row["n"] as Int == count && row["lastSeq"] as Int64? == lastSeq
        }
    }

    public func recordedDetails(_ query: DetailQuery) throws -> (total: Int, items: [Detail], scopeUnchecked: Bool) {
        try readRecorded { db in
            let page = try Self.selectDetails(query, in: db, counting: true)
            let scopeUnchecked = try Self.hasUnreadableScope(query, in: db)
            return (page.total, page.items, scopeUnchecked)
        }
    }

    package func recordedReview(kind: String, after: (seq: Int64, anchor: String)?, limit: Int, byteBudget: Int) throws
        -> (total: Int, items: [Detail], lostAnchor: Bool) {
        try readRecorded { db in
            var query = DetailQuery(sources: [TurnTracePersistLane.source], kinds: [kind], limit: limit)
            if let after {
                let row = try Row.fetchOne(db, sql: "SELECT \(Self.detailColumns) FROM detail WHERE seq = ? AND source = ? AND kind = ?",
                    arguments: [after.seq, TurnTracePersistLane.source, kind])
                if let row, Detail(row: row).reviewAnchor == after.anchor { query.after = after.seq }
            }
            query.byteBudget = byteBudget
            let page = try Self.selectDetails(query, in: db, counting: true)
            return (page.total, page.items, after != nil && query.after == nil)
        }
    }

    private static func hasUnreadableScope(_ query: DetailQuery, in db: Database) throws -> Bool {
        guard query.conversation != nil || query.dispatchAction != nil else { return false }
        let scope = query.conversation == nil ? " AND (source = 'trace' AND kind = 'tool.dispatch') IS TRUE" : ""
        return try Int.fetchOne(db, sql: "SELECT 1 FROM detail WHERE NOT \(detailJSONValid)\(scope) LIMIT 1") != nil
    }

    package nonisolated func recordedDispatchOutcomes(turnID: String) throws -> [String] {
        let status = """
            (CASE WHEN row ->> '$.payload.receipt.resultClass' = 'cancelled' THEN 'cancelled' ELSE row ->> '$.payload.status' END)
            """
        let detail = """
            CASE WHEN \(status) IN ('failed', 'cancelled')
            THEN coalesce(row ->> '$.payload.receipt.errorDetail', row ->> '$.payload.errorDetail')
            ELSE row ->> '$.payload.receipt.outcomeDetail' END
            """
        return try readRecorded { db in
            try String.fetchAll(db, sql: """
                SELECT \(Self.dispatchedAction) || ': ' || \(status) || coalesce(', ' || (\(detail)), '') FROM detail
                WHERE source = ? AND subject = ? AND \(Self.closingDispatch)
                    AND length(\(Self.dispatchedAction)) > 0 AND \(status) IN ('ok', 'failed', 'cancelled')
                GROUP BY 1 ORDER BY min(seq) LIMIT 8
                """, arguments: [TurnTracePersistLane.source, turnID])
        }
    }

    nonisolated func readDispatchReceipts(_ query: DetailQuery, visit: (String, [String: JSONValue]) -> Void) throws {
        guard let found = try Self.conditions(query) else { return }
        let sql = """
            SELECT subject, json_remove(row -> '$.payload', '$.args', '$.result', '$._preview', '$.called') AS payload
            FROM detail WHERE \(found.clauses.joined(separator: " AND ")) AND subject = (row ->> '$.turnId')
            """
        do {
            try readRecorded { db in
                let rows = try Row.fetchCursor(db, sql: sql, arguments: found.arguments)
                while let row = try rows.next() {
                    let payload: String = row["payload"]
                    guard let fields = try JSONValue.parse(Data(payload.utf8)).objectValue else { throw CocoaError(.fileReadCorruptFile) }
                    visit(row["subject"], fields)
                }
            }
        } catch CocoaError.fileReadNoSuchFile { return }
    }

    private static func conditions(_ query: DetailQuery) throws -> (clauses: [String], arguments: StatementArguments)? {
        var clauses: [String] = [], arguments = StatementArguments()
        if let ids = query.closingDispatchIDs {
            guard !ids.isEmpty else { return nil }
            clauses.append("\(closingDispatch) AND \(receiptID) IN (SELECT value FROM json_each(?))")
            arguments += [String(decoding: try JSONEncoder().encode(ids), as: UTF8.self)]
        }
        if let ids = query.dispatchMessageIDs {
            guard !ids.isEmpty else { return nil }
            clauses.append("\(closingDispatch) AND (row ->> '$.payload.receipt.resultReceipt.message_facts.id') IN (SELECT value FROM json_each(?))")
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
            clauses.append("subject IN (SELECT value FROM json_each(?))")
            arguments += [String(decoding: try JSONEncoder().encode(subjects), as: UTF8.self)]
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
            let match = "\(detailConversation) = ?"
            clauses.append(query.includeUnreadableScope ? "(\(match) OR seq IN (SELECT seq FROM detail WHERE NOT \(detailJSONValid)))" : match)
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
        for key in query.bearingObject {
            clauses.append("json_type(row, ?) = 'object'")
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
        let order = query.newestFirst ? " ORDER BY seq DESC" : " ORDER BY seq"
        var window = query.limit.map { " LIMIT \(max(0, $0))" } ?? (query.offset == nil ? "" : " LIMIT -1")
        if let offset = query.offset { window += " OFFSET \(max(0, offset))" }
        guard let budget = query.byteBudget else {
            let items = try Row.fetchAll(db, sql: "SELECT \(detailColumns) FROM detail" + matching + order + window, arguments: arguments)
                .map(Detail.init(row:))
            return (counting ? total : items.count, items)
        }
        var chosen: [Int64] = [], bytes = 0
        let sizes = try Row.fetchCursor(db, sql: "SELECT seq, octet_length(row) AS bytes FROM detail" + matching + order + window,
                                        arguments: arguments)
        while let size = try sizes.next() {
            bytes += size["bytes"] as Int? ?? 0
            if bytes > budget, !chosen.isEmpty { break }
            chosen.append(size["seq"])
        }
        guard !chosen.isEmpty else { return (counting ? total : 0, []) }
        let items = try Row.fetchAll(db, sql: "SELECT \(detailColumns) FROM detail WHERE seq IN (SELECT value FROM json_each(?))" + order,
                                     arguments: [String(decoding: try JSONEncoder().encode(chosen), as: UTF8.self)]).map(Detail.init(row:))
        return (counting ? total : items.count, items)
    }

    func attentionLanding(on node: String) throws -> (boundary: Detail?, after: [Detail], through: Int64) {
        try database().read { db in
            let attention = "SELECT \(Self.detailColumns) FROM detail WHERE source = '\(Attention.detailSource)' AND kind = "
            let boundary = try Row.fetchOne(db, sql: attention + "'\(Attention.igniteKind)' AND subject = ? ORDER BY seq DESC LIMIT 1",
                                            arguments: [node]).map(Detail.init(row:))
            let after = boundary?.seq ?? Int64.min
            let weighed = attention + "'\(Attention.weighKind)' AND \(Self.weighedNode)"
            let rows = try Row.fetchAll(db, sql: attention + "'\(Attention.restoreKind)' AND subject = ? AND seq > ?"
                + " UNION ALL " + weighed + " = ? AND seq > ? UNION ALL " + weighed + " IS NULL AND seq > ? ORDER BY seq",
                arguments: [node, after, node, after, after])
            return (boundary, rows.map(Detail.init(row:)), try Int64.fetchOne(db, sql: "SELECT MAX(seq) FROM detail") ?? 0)
        }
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

    public enum MaintenancePass: Sendable { case notDue, completed, deferred }

    @discardableResult
    public func maintainIfDue() -> MaintenancePass {
        let now = Date()
        guard now.timeIntervalSince(detailsForgottenAt) >= 6 * 3_600 else { return .notDue }
        detailsForgottenAt = now
        let root = path.deletingLastPathComponent().deletingLastPathComponent()
        do {
            guard try forgetPastHorizon(now) else { return .deferred }
            RepairOwed.settle(root, operation: Self.maintenanceOperation, evidence: .init(source: "maintenance", id: UUID().uuidString.lowercased()))
            return .completed
        } catch {
            Self.log("experience record maintenance owed: %@", error.localizedDescription)
            RepairOwed.owe(root, id: Self.maintenanceOperation, kind: .run, operation: Self.maintenanceOperation, owner: path.path,
                words: "The written detail stands; pruning past seven days or compacting the record failed and is owed: "
                    + error.localizedDescription)
            return .deferred
        }
    }

    private static let maintenanceOperation = "experiences.maintenance"

    private func forgetPastHorizon(_ now: Date) throws -> Bool {
        _ = try write(changesExperiences: false, changesLLMCalls: { _ in true }) { db in
            let marks = Self.retainedAttentionKinds.map { _ in "?" }.joined(separator: ",")
            var arguments: StatementArguments = [now.addingTimeInterval(-Self.detailHorizon).timeIntervalSince1970, Attention.detailSource]
            arguments += StatementArguments(Self.retainedAttentionKinds)
            try db.execute(sql: "DELETE FROM detail WHERE at < ? AND NOT (source = ? AND kind IN (\(marks)))", arguments: arguments)
        }
        return try compactWhenMostlyFree()
    }

    private func compactWhenMostlyFree() throws -> Bool {
        let folder = path.deletingLastPathComponent()
        return try database().writeWithoutTransaction { db -> Bool in
            guard let free = try Int64.fetchOne(db, sql: "PRAGMA freelist_count"),
                  let pages = try Int64.fetchOne(db, sql: "PRAGMA page_count"),
                  let pageSize = try Int64.fetchOne(db, sql: "PRAGMA page_size"), free * 4 > pages else { return true }
            let available = try folder.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity.map { Int64($0) } ?? 0
            guard available >= pages * pageSize else {
                Self.log("experience record compaction waits for disk: %@ free, the record holds %@",
                         Self.shownBytes(available), Self.shownBytes(pages * pageSize))
                return false
            }
            try db.execute(sql: "PRAGMA temp_store = FILE")
            defer { try? db.execute(sql: "PRAGMA temp_store = MEMORY") }
            try db.execute(sql: "VACUUM")
            return true
        }
    }

    public static func diskStorageOwner(dataRoot: URL) -> DiskStorageOwner {
        DiskStorageOwner(id: "experiences", plan: {
            DiskStorageOwner.Plan(owner: "experiences", roots: ["experiences"], policy: """
                The experience record is memory; Clean Up keeps it. Detail older than seven days is pruned, and the file is compacted once a \
                quarter of it is free and the disk has room for a copy, at a quiet moment after a turn.
                """, candidates: [:], notes: try ExperienceStore.at(dataRoot).storageNotes())
        }, reclaim: { _ in [] })
    }

    nonisolated func storageNotes() throws -> [String] {
        let measured: (size: Int64, free: Int64)
        do {
            measured = try readRecorded { db -> (size: Int64, free: Int64) in
                guard let pages = try Int64.fetchOne(db, sql: "PRAGMA page_count"),
                      let free = try Int64.fetchOne(db, sql: "PRAGMA freelist_count"),
                      let pageSize = try Int64.fetchOne(db, sql: "PRAGMA page_size") else { throw CocoaError(.fileReadCorruptFile) }
                return (pages * pageSize, free * pageSize)
            }
        } catch CocoaError.fileReadNoSuchFile { return ["There is no experience record yet."] }
        return ["experiences/experiences.sqlite holds \(Self.shownBytes(measured.size)); \(Self.shownBytes(measured.free)) of it is free pages "
                + "the record reuses before it grows."]
    }

    private static func shownBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .binary)
    }

    public func withWritesHeld<T: Sendable>(_ body: @Sendable () throws -> T) throws -> T {
        try body()
    }

    public nonisolated func offDiskSnapshot() throws -> DatabaseSnapshot {
        try recordedPool().makeSnapshot()
    }

    public static func exportOffDiskBackup(from record: DatabaseSnapshot, to destination: URL) throws {
        var configuration = Configuration()
        configuration.foreignKeysEnabled = false
        let copy = try DatabaseQueue(path: destination.path, configuration: configuration)
        let tables = ["experience", "event", "experience_address", "detail"]
        let retained = Self.retainedAttentionKinds.map { "'\($0)'" }.joined(separator: ", ")
        try record.read { src in
            try copy.write { db in
                for table in tables {
                    let schema = "FROM sqlite_schema WHERE tbl_name = '\(table)' AND sql IS NOT NULL"
                    guard let ddl = try String.fetchOne(src, sql: "SELECT sql \(schema) AND type = 'table'") else { continue }
                    try db.execute(sql: ddl)
                    let filter = table == "detail" ? " WHERE source = '\(Attention.detailSource)' AND kind IN (\(retained))" : ""
                    let rows = try Row.fetchCursor(src, sql: "SELECT * FROM \(table)\(filter)")
                    let insert = "INSERT INTO \(table) VALUES (\(Array(repeating: "?", count: rows.columnCount).joined(separator: ", ")))"
                    while let row = try rows.next() {
                        try Task.checkCancellation()
                        try db.cachedStatement(sql: insert).execute(arguments: StatementArguments(row.databaseValues))
                    }
                    for index in try String.fetchAll(src, sql: "SELECT sql \(schema) AND type = 'index'") { try db.execute(sql: index) }
                }
                try db.execute(sql: "SELECT id FROM experience LIMIT 0; SELECT seq FROM event LIMIT 0; SELECT seq FROM detail LIMIT 0")
                if try String.fetchOne(src, sql: "SELECT name FROM sqlite_schema WHERE name = 'sqlite_sequence'") != nil {
                    let names = tables.map { "'\($0)'" }.joined(separator: ", ")
                    try db.execute(sql: "DELETE FROM sqlite_sequence WHERE name IN (\(names))")
                    for row in try Row.fetchAll(src, sql: "SELECT name, seq FROM sqlite_sequence WHERE name IN (\(names))") {
                        try db.execute(sql: "INSERT INTO sqlite_sequence (name, seq) VALUES (?, ?)", arguments: StatementArguments(row.databaseValues))
                    }
                }
                if let version = try Int64.fetchOne(src, sql: "PRAGMA user_version") { try db.execute(sql: "PRAGMA user_version = \(version)") }
            }
        }
        try copy.close()
    }

    private static let retainedAttentionKinds = [Attention.weighKind, Attention.igniteKind, Attention.restoreKind,
                                                 Attention.batchKind, Attention.batchClaimKind, Attention.batchEndKind,
                                                 Attention.batchVerdictKind, Attention.nightKind]
    static let detailColumns = """
        seq, source, at, subject, kind, CASE typeof(row) WHEN 'blob' THEN CASE WHEN \(detailJSONValid) THEN json(row) END ELSE row END AS row, once
        """
    private static let detailJSONValid = "json_valid(row, 9)"
    private static let detailConversation = """
        (CASE WHEN \(detailJSONValid) THEN json_extract(row,
            CASE WHEN source = 'trust' AND kind = 'consent' THEN '$.origin.session_id' ELSE '$.sessionId' END) END)
        """
    private static let weighedNode = """
        (CASE WHEN \(detailJSONValid) THEN CASE json_type(row, '$.node') WHEN 'text' THEN row ->> '$.node' END END)
        """
    private static let closingDispatch = "kind = 'tool.dispatch' AND CASE WHEN json_valid(row, 5) THEN row ->> '$.payload.phase' END = 'end'"
    private static let receiptID = "(row ->> '$.payload.receipt.id')"
    private static let dispatchedAction = "(CASE WHEN json_valid(row, 5) THEN row ->> '$.payload.receipt.action' END)"
    static let transcriptMessageKey = """
        (CASE WHEN json_valid(born) THEN CASE
            WHEN json_array_length(born, '$.evidence') > 3
              OR json_extract(born, '$.evidence[1].source') GLOB 'chat/messages/*'
              OR json_extract(born, '$.evidence[2].source') GLOB 'chat/messages/*' THEN ''
            WHEN json_extract(born, '$.evidence[0].source') GLOB 'chat/messages/*' THEN CASE
                WHEN json_type(born, '$.evidence[0].id') = 'text'
                 AND length(json_extract(born, '$.evidence[0].id')) = length(CAST(json_extract(born, '$.evidence[0].id') AS BLOB))
                THEN json_extract(born, '$.evidence[0].id') ELSE '' END
        END END)
        """
    static let answerCauseKey = """
        (CASE WHEN json_valid(born) THEN CASE
            WHEN json_array_length(born, '$.cause') = 1 AND json_type(born, '$.cause[0]') = 'text'
                THEN json_extract(born, '$.cause[0]')
            WHEN json_array_length(born, '$.cause') > 0 THEN ''
        END END)
        """

    static let detailSchema = """
        CREATE TABLE IF NOT EXISTS detail (seq INTEGER PRIMARY KEY AUTOINCREMENT, source TEXT NOT NULL, at REAL NOT NULL,
                                           subject TEXT NOT NULL, kind TEXT NOT NULL, row TEXT NOT NULL, once TEXT);
        CREATE INDEX IF NOT EXISTS detail_source_at ON detail(source, at);
        CREATE INDEX IF NOT EXISTS detail_subject ON detail(subject, seq);
        CREATE INDEX IF NOT EXISTS detail_kind_at ON detail(kind, at);
        CREATE INDEX IF NOT EXISTS detail_kind_seq ON detail(kind, seq);
        CREATE INDEX IF NOT EXISTS detail_source_kind_subject_seq ON detail(source, kind, subject, seq);
        CREATE INDEX IF NOT EXISTS detail_weighed_node ON detail(\(weighedNode), seq)
            WHERE source = '\(Attention.detailSource)' AND kind = '\(Attention.weighKind)';
        CREATE INDEX IF NOT EXISTS detail_closing_receipt ON detail(\(receiptID), at) WHERE \(closingDispatch);
        CREATE INDEX IF NOT EXISTS detail_dispatch_action ON detail(\(dispatchedAction), seq) WHERE kind = 'tool.dispatch';
        CREATE INDEX IF NOT EXISTS detail_at ON detail(at);
        CREATE UNIQUE INDEX IF NOT EXISTS detail_once ON detail(once) WHERE once IS NOT NULL;
        CREATE INDEX IF NOT EXISTS detail_unreadable ON detail(seq) WHERE NOT \(detailJSONValid);
        CREATE INDEX IF NOT EXISTS detail_conversation ON detail(\(detailConversation), seq);
        CREATE INDEX IF NOT EXISTS experience_kind_at ON experience(kind, at);
        CREATE INDEX IF NOT EXISTS experience_transcript_message ON experience(\(transcriptMessageKey)) WHERE kind IN ('heard', 'answer');
        CREATE INDEX IF NOT EXISTS experience_answer_cause ON experience(\(answerCauseKey)) WHERE kind = 'answer';
        CREATE INDEX IF NOT EXISTS experience_open_domain ON experience(
            CASE WHEN json_valid(born) THEN json_extract(born, '$.outcome.domain') END
        ) WHERE open;
        """
}
