import Foundation
import NativeAgentShared
import GRDB
import NativeAgentCore
import PersistenceCore
import Synchronization
// Blueprint: | `ExperienceStore+Detail.swift` | The one commit, detail storage, exchange lookup keys, quiet maintenance, retained attention provenance and off-disk snapshots |

extension ExperienceStore {
    public struct Detail: Sendable, Equatable {
        public let seq: Int64
        public let source: String
        public let at: Date
        public let subject: String
        public let kind: String
        public private(set) var row: Data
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
            self.row = Data(((row["row"] as String?) ?? "").utf8)
            once = row["once"]
        }

        init(historical row: Row, in db: Database, through: Date? = nil) throws {
            self.init(row: row)
            if source == TurnTracePersistLane.source, kind == "tool.dispatch",
               self.row.range(of: Data("pictureSheet".utf8)) != nil,
               case .object(var fields)? = try? JSONValue.parse(self.row),
               let account = fields["actAccount"], TurnTracePersistLane.needsSight(account) {
                var arguments: StatementArguments = [subject]
                let sql = ExperienceStore.shownSheets(subject: "?", through: through, arguments: &arguments)
                let shown = try Set(String.fetchAll(db, sql: sql, arguments: arguments))
                fields["actAccount"] = TurnTracePersistLane.witnessed(account, shown: shown)
                self.row = try JSONValue.object(fields).serializedData(pretty: false)
            }
            guard source == Attention.detailSource, kind == Attention.weighKind,
                  case .object(var fields) = try JSONValue.parse(self.row),
                  case .object(var felt)? = fields["felt"],
                  let revision = felt.removeValue(forKey: "notebook_revision")?.stringValue else { return }
            guard let text = try String.fetchOne(db, sql: "SELECT body FROM attention_notebook WHERE revision = ?", arguments: [revision]),
                  SHA256Hex.of(utf8: text) == revision else {
                throw Attention.RecordError.malformedDetail(seq, "Notebook revision missing or damaged: \(revision)")
            }
            felt["notebook"] = try JSONValue.parse(Data(text.utf8))
            fields["felt"] = .object(felt)
            self.row = Data(try JSONValue.object(fields).serialize(pretty: false).utf8)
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
        public var about: String?
        package var exactID: String?
        package var deskLooks: Bool?
        package var namedSubjects: [SubjectNames] = []
        public var facets: [Facet: String] = [:]
        public var by: Facet?
        var messageTurns: [MessageTurn]?
        package var liveCalls: [String: String]?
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
    public func note(_ details: [Detail], durable: Bool = false, keeping latest: [String: Int] = [:]) throws -> [Int64?] {
        guard !details.isEmpty else { return [] }
        for detail in details where detail.row.count > Self.maxRowBytes { throw DetailError.tooLarge(detail.kind, detail.row.count) }
        return try write(
            durable: durable,
            changesLLMCalls: { sequences in
                zip(details, sequences).contains { $1 != nil && Self.isLLMCall($0) }
            }
        ) { db in
            let noted = try details.map { try Self.insert($0, db) }
            for detail in details {
                guard let kept = latest[detail.kind] else { continue }
                let key: StatementArguments = [detail.source, detail.kind, detail.subject]
                try db.execute(sql: """
                    DELETE FROM detail WHERE source = ? AND kind = ? AND subject = ? AND seq <= (
                        SELECT seq FROM detail WHERE source = ? AND kind = ? AND subject = ? ORDER BY seq DESC LIMIT 1 OFFSET ?)
                    """, arguments: key + key + [kept])
            }
            return noted
        }
    }

    @discardableResult
    public func note(_ detail: Detail, durable: Bool = false, unless already: @Sendable ([Detail]) throws -> Bool) throws -> Bool {
        try noteGuarded(detail, durable: durable) { next in
            var existing: [Detail] = []
            while let detail = try next() { existing.append(detail) }
            return try already(existing)
        } != nil
    }

    typealias NextDetail = () throws -> Detail?

    static func withDetails<T>(_ db: Database, subject: String, source: String, historical: Bool = false,
                               _ visit: (NextDetail) throws -> T) throws -> T {
        let rows = try Row.fetchCursor(db, sql: "SELECT \(detailColumns) FROM detail WHERE subject = ? AND source = ? ORDER BY seq",
                                       arguments: [subject, source])
        return try visit {
            guard let row = try rows.next() else { return nil }
            return historical ? try Detail(historical: row, in: db) : Detail(row: row)
        }
    }

    func noteGuarded(_ detail: Detail, durable: Bool, unless already: @Sendable (NextDetail) throws -> Bool) throws -> Int64? {
        guard detail.row.count <= Self.maxRowBytes else { throw DetailError.tooLarge(detail.kind, detail.row.count) }
        return try write(
            durable: durable,
            changesLLMCalls: { $0 != nil && Self.isLLMCall(detail) }
        ) { db -> Int64? in
            guard try !Self.withDetails(db, subject: detail.subject, source: detail.source, already) else { return nil }
            return try Self.insert(detail, db)
        }
    }

    @discardableResult
    public func note(_ detail: Detail, durable: Bool = false, unlessLatest already: @Sendable (Detail?) throws -> Bool) throws -> Bool {
        guard detail.row.count <= Self.maxRowBytes else { throw DetailError.tooLarge(detail.kind, detail.row.count) }
        return try write(
            durable: durable,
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
        moved: ((T) -> [Experience])? = nil,
        changesLLMCalls: ((T) -> Bool)? = nil,
        _ body: (Database) throws -> T
    ) throws -> T {
        let written: (result: T, wroteRows: Bool)
        do { written = try committedWrite(durable: durable, body) }
        catch let error as DatabaseError { failed(error.localizedDescription); throw error }
        catch { held.withLock { $0.empty() }; throw error }
        let rows = moved?(written.result) ?? []
        take(rows, llmCalls: changesLLMCalls?(written.result) ?? false)
        let retryDebt = written.wroteRows && committed()
        if !rows.isEmpty { tell(rows) }
        if retryDebt { drainOwed() }
        return written.result
    }

    private func committedWrite<T>(durable: Bool, _ body: (Database) throws -> T) throws -> (result: T, wroteRows: Bool) {
        try database().writeWithoutTransaction { db in
            var originalFullSync: Int?
            if durable {
                guard let original = try Int.fetchOne(db, sql: "PRAGMA fullfsync"), original == 0 || original == 1 else {
                    throw DetailError.unreadableFullSync
                }
                originalFullSync = original
                if original == 0 { try db.execute(sql: "PRAGMA fullfsync = ON") }
            }
            var outcome: Result<T, Error>?
            var committed = false, wroteRows = false
            do {
                try db.inTransaction(.immediate) {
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
                    Self.log("experience write committed; fullfsync was not restored: %@", error.localizedDescription)
                }
            }
            guard let outcome else { throw DetailError.missingTransactionResult }
            return (try outcome.get(), wroteRows)
        }
    }

    @concurrent public nonisolated func details(_ query: DetailQuery) async throws -> [Detail] {
        if query.sources?.isEmpty == true || query.subjects?.isEmpty == true || query.kinds?.isEmpty == true { return [] }
        return try await reading { try Self.selectDetails(query, in: $0) }
    }

    @concurrent nonisolated func visitDetails<Found: Sendable>(_ query: DetailQuery, into found: Found,
                                                               _ visit: @Sendable (inout Found, Detail) throws -> Bool) async throws -> Found {
        guard let conditions = try Self.conditions(query), !conditions.clauses.isEmpty else { return found }
        return try await reading { db in
            var found = found
            let rows = try Row.fetchCursor(db, sql: "SELECT \(Self.detailColumns) FROM detail WHERE "
                + conditions.clauses.joined(separator: " AND ") + " ORDER BY at DESC, seq DESC", arguments: conditions.arguments)
            while let row = try rows.next() {
                try Task.checkCancellation()
                guard try visit(&found, Detail(historical: row, in: db, through: query.through)) else { break }
            }
            return found
        }
    }

    @concurrent public nonisolated func recordedDetails(_ query: DetailQuery, rows: Bool = true) async throws
        -> (tally: Tally, items: [Detail], scopeUnchecked: Bool) {
        let page = try await recordedCalls(query, messages: [], rows: rows)
        return (page.tally, page.items, page.scopeUnchecked)
    }

    static func hasUnreadableScope(_ query: DetailQuery, in db: Database) throws -> Bool {
        guard query.conversation != nil || query.exactID.map({ Int64($0) == nil }) == true || query.dispatchAction != nil || query.about != nil || !query.namedSubjects.isEmpty || !query.facets.isEmpty
            || query.by?.isColumn == false else { return false }
        var scope = "", arguments = StatementArguments()
        if query.conversation == nil, let kinds = query.kinds {
            scope = " AND +kind IN (SELECT value FROM json_each(?))"
            arguments += [String(decoding: try JSONEncoder().encode(kinds), as: UTF8.self)]
        }
        return try Int.fetchOne(db, sql: "SELECT 1 FROM detail WHERE NOT \(detailJSONValid)\(scope) LIMIT 1", arguments: arguments) != nil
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

    private static func shownSheets(subject: String, through: Date?, arguments: inout StatementArguments) -> String {
        if let through { arguments += [through.timeIntervalSince1970] }
        return """
            SELECT sheet.value FROM detail AS delivery,
                json_each(CASE WHEN json_valid(delivery.row, 9) THEN delivery.row END, '$.payload.sheets') AS sheet
            WHERE delivery.source = '\(TurnTracePersistLane.source)' AND delivery.kind = '\(TurnTracePersistLane.sheetsShown)'
                AND delivery.subject = \(subject) \(through == nil ? "" : "AND delivery.at <= ?")
                AND sheet.type = 'text' AND sheet.value <> '' AND CASE WHEN json_valid(delivery.row, 9) THEN
                    delivery.row ->> '$.turnId' = delivery.subject AND delivery.row ->> '$.kind' = delivery.kind
                    AND json_type(delivery.row, '$.ts') = 'text' AND json_type(delivery.row, '$.payload.sheets') = 'array' END
            """
    }

    static func conditions(_ query: DetailQuery) throws -> (clauses: [String], arguments: StatementArguments)? {
        var clauses: [String] = [], arguments = StatementArguments()
        let unended = """
            (NOT (\(beginning)) OR NOT EXISTS (
                SELECT 1 FROM detail AS ending WHERE \(closingDispatch)
                AND \(dispatchKey) = \(dispatchKeyFor("detail.row"))
                AND ending.subject = detail.subject AND ending.source = detail.source))
            """
        if let id = query.exactID {
            if let seq = Int64(id) {
                clauses.append("seq = ?")
                arguments += [seq]
            } else {
                clauses.append("(once = ? OR (kind = 'tool.dispatch' AND CASE WHEN \(detailJSONValid) THEN (\(receiptID) = ? OR row ->> '$.actAccount.id' = ? OR \(dispatchKey) = ?) AND \(unended) END))")
                arguments += [id, id, id, id]
            }
        }
        if let looks = query.deskLooks {
            clauses.append("(kind = 'tool.dispatch' AND \(Facet.did.ofDetail) IS 'looked') IS \(looks ? 1 : 0)")
        }
        if let links = query.messageTurns {
            let matches = links.filter { $0.turn != nil }
            guard !matches.isEmpty else { return nil }
            clauses.append("""
                (subject, \(detailConversation)) IN
                    (SELECT value ->> '$.turn', value ->> '$.session' FROM json_each(?))
                """)
            arguments += [String(decoding: try JSONEncoder().encode(matches), as: UTF8.self)]
        }
        if let ids = query.closingDispatchIDs {
            guard !ids.isEmpty else { return nil }
            clauses.append("\(closingDispatch) AND \(receiptID) IN (SELECT value FROM json_each(?))")
            arguments += [String(decoding: try JSONEncoder().encode(ids), as: UTF8.self)]
        }
        if let ids = query.dispatchMessageIDs {
            guard !ids.isEmpty else { return nil }
            clauses.append("\(closingDispatch) AND coalesce(row ->> '$.payload.receipt.resultReceipt.message_facts.id', row ->> '$.payload.receipt.resultReceipt.result.message_facts.id') IN (SELECT value FROM json_each(?))")
            arguments += [String(decoding: try JSONEncoder().encode(ids), as: UTF8.self)]
        }
        if let action = query.dispatchAction {
            clauses.append("kind = 'tool.dispatch' AND \(dispatchedAction) = ?")
            arguments += [action]
        }
        for (facet, value) in query.facets.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            let field = try query.expression(facet, arguments: &arguments)
            clauses.append("\(field) = ?")
            arguments += [value]
        }
        for names in query.namedSubjects + (query.about.map { [SubjectNames(exact: $0)] } ?? []) {
            let subject = names.matches("subject", arguments: &arguments)
            let thing = names.matches("value ->> '$.thing'", arguments: &arguments)
            var evidence = "EXISTS (SELECT 1 FROM json_each(row, '$.actAccount.about') WHERE CASE WHEN type = 'object' THEN \(thing) END)"
            if !names.single {
                let handle = names.matches("row ->> '$.actAccount.outcome.handle'", arguments: &arguments)
                let id = names.matches("row ->> '$.actAccount.outcome.id'", arguments: &arguments)
                evidence = "(\(evidence) OR \(handle) OR \(id))"
            }
            let shown = shownSheets(subject: "detail.subject", through: query.through, arguments: &arguments)
            let promised = names.single ? "0" : names.matches("row ->> '$.payload.id'", arguments: &arguments)
            clauses.append("""
                (\(subject) OR (kind = 'tool.dispatch' AND CASE WHEN \(detailJSONValid) THEN
                    \(evidence)
                    AND (json_type(row, '$.actAccount.pictureSheet') IS NULL OR row ->> '$.actAccount.pictureSheet' IN (\(shown))) END)
                    OR (kind = 'memory.promise' AND CASE WHEN \(detailJSONValid) THEN \(promised) END))
                """)
        }
        if query.liveCalls != nil, query.exactID == nil {
            clauses.append(unended)
            clauses.append("(kind <> 'tool.dispatch' OR NOT \(carriesOutTheCallAbove))")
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

    static func selectDetails(_ query: DetailQuery, in db: Database) throws -> [Detail] {
        guard let found = try conditions(query) else { return [] }
        let clauses = found.clauses, arguments = found.arguments
        let matching = clauses.isEmpty ? "" : " WHERE " + clauses.joined(separator: " AND ")
        let order = query.newestFirst ? " ORDER BY seq DESC" : " ORDER BY seq"
        var window = query.limit.map { " LIMIT \(max(0, $0))" } ?? (query.offset == nil ? "" : " LIMIT -1")
        if let offset = query.offset { window += " OFFSET \(max(0, offset))" }
        var leading = StatementArguments()
        let columns = try query.columns(arguments: &leading)
        guard let budget = query.byteBudget else {
            return try Row.fetchAll(db, sql: "SELECT \(columns) FROM detail" + matching + order + window, arguments: leading + arguments)
                .map { try Detail(historical: $0, in: db, through: query.through) }
        }
        var chosen: [Int64] = [], bytes = 0
        let size = """
            octet_length(row) + CASE WHEN source = '\(Attention.detailSource)' AND kind = '\(Attention.weighKind)' THEN
                coalesce((SELECT octet_length(body) FROM attention_notebook WHERE revision = detail.row ->> '$.felt.notebook_revision'), 0)
                ELSE 0 END
            """
        let sizes = try Row.fetchCursor(db, sql: "SELECT seq, \(size) AS bytes FROM detail" + matching + order + window,
                                        arguments: arguments)
        while let size = try sizes.next() {
            bytes += size["bytes"] as Int? ?? 0
            if bytes > budget, !chosen.isEmpty { break }
            chosen.append(size["seq"])
        }
        guard !chosen.isEmpty else { return [] }
        leading += [String(decoding: try JSONEncoder().encode(chosen), as: UTF8.self)]
        return try Row.fetchAll(db, sql: "SELECT \(columns) FROM detail WHERE seq IN (SELECT value FROM json_each(?))" + order,
                                arguments: leading).map { try Detail(historical: $0, in: db, through: query.through) }
    }

    @concurrent package nonisolated func workHour(_ id: String, moment: String) async throws -> (members: [Experience], rows: [Detail]) {
        try await reading { db in
            guard let thought = try Self.original("thought:" + id, in: db)?.thought,
                  thought.kind == "work", thought.happenings.first == moment else {
                throw Attention.RecordError.missingMembership(id)
            }
            let ids = [id] + Array(thought.happenings.dropFirst())
            let members = try Self.happenings(ids, on: nil, in: db)
            return (members, try Self.weighRows(ids, in: db))
        }
    }

    static func weighRows(_ ids: [String], before: Int64? = nil, in db: Database) throws -> [Detail] {
        let query = DetailQuery(sources: [Attention.detailSource], subjects: ids, kinds: [Attention.weighKind], before: before)
        guard let found = try conditions(query) else { return [] }
        let sql = "SELECT \(detailColumns) FROM detail WHERE " + found.clauses.joined(separator: " AND ") + " ORDER BY seq"
        return try Row.fetchAll(db, sql: sql, arguments: found.arguments).map(Detail.init(row:))
    }

    @concurrent package nonisolated func previousWeighing(on node: String, for current: Experience, epoch: UInt64) async throws -> JSONValue? {
        guard let happening = current.happening, current.steeredBy != nil else { return nil }
        return try await reading { db in
            let rows = try Row.fetchCursor(db, sql: """
                SELECT \(Self.detailColumns), (SELECT born FROM experience WHERE id = detail.subject) AS birth
                FROM detail WHERE source = '\(Attention.detailSource)' AND kind = '\(Attention.weighKind)'
                  AND \(Self.weighedNode) = ? AND seq > coalesce((
                    SELECT max(seq) FROM detail WHERE source = ? AND kind = ? AND subject = ?
                  ), 0) AND coalesce(row ->> '$.about' = ?, 1) AND row ->> '$.door' = ?
                ORDER BY seq DESC
                """, arguments: [node, Attention.detailSource, Attention.igniteKind, node, happening.subject, happening.door])
            while let row = try rows.next() {
                guard let birth: String = row["birth"] else { throw Attention.RecordError.missingHappening(row["subject"]) }
                let earlier = try Self.decoder.decode(Experience.self, from: Data(birth.utf8))
                guard Attention.sameSubject(earlier, current) else { continue }
                let detail = Detail(row: row)
                let fields = try JSONValue.parse(detail.row).objectValue
                guard (fields?["epoch"] ?? .string("0")) == .string(String(epoch)) else { return nil }
                guard let worth = fields?["worth"]?.numberValue(coercingStrings: false, finiteOnly: true), worth >= 0 else {
                    throw Attention.RecordError.malformedDetail(detail.seq, "Invalid preceding worth")
                }
                return Attention.previous(earlier, worth: worth, said: fields?["said"])
            }
            return nil
        }
    }

    @concurrent nonisolated func attentionLanding(on node: String) async throws -> (boundary: Detail?, after: [Detail], through: Int64) {
        try await reading { db in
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

    public nonisolated func lastDetailSeq() async throws -> Int64? {
        try await reading { try Int64.fetchOne($0, sql: "SELECT MAX(seq) FROM detail") }
    }

    @concurrent nonisolated func thinkingDetails(
        from weekStart: Date,
        through now: Date,
        after: Int64?
    ) async throws -> (details: [Detail], maxDetailSeq: Int64, hasFuture: Bool, watermark: ThinkingWatermark?) {
        try await opening()
        let watermark = thinkingWatermark()
        let query = DetailQuery(
            sources: [TurnTracePersistLane.source],
            kinds: ["llm.call"],
            from: weekStart,
            through: now,
            after: after
        )
        let (items, maxDetailSeq, hasFuture) = try readRecorded { db -> ([Detail], Int64, Bool) in
            let items = try Self.selectDetails(query, in: db)
            let maxSeq = try Int64.fetchOne(db, sql: "SELECT COALESCE(MAX(seq), 0) FROM detail") ?? 0
            let hasFuture = try Int.fetchOne(
                db,
                sql: "SELECT 1 FROM detail WHERE source = ? AND kind = ? AND at > ? LIMIT 1",
                arguments: [TurnTracePersistLane.source, "llm.call", now.timeIntervalSince1970]
            ) != nil
            return (items, maxSeq, hasFuture)
        }
        return (items, maxDetailSeq, hasFuture, watermark)
    }

    static func insert(_ detail: Detail, _ db: Database) throws -> Int64? {
        if let once = detail.once,
           try Int64.fetchOne(db.cachedStatement(sql: "SELECT seq FROM detail WHERE once = ?"), arguments: [once]) != nil { return nil }
        let retained = detail.source == Attention.detailSource && retainedAttentionKinds.contains(detail.kind)
        var text = String(decoding: detail.row, as: UTF8.self)
        if retained, detail.kind == Attention.weighKind, case .object(var fields) = try JSONValue.parse(detail.row),
           case .object(var felt)? = fields["felt"], let notebook = felt.removeValue(forKey: "notebook") {
            let body = try notebook.serialize(pretty: false)
            let revision = SHA256Hex.of(utf8: body)
            try db.cachedStatement(sql: "INSERT INTO attention_notebook VALUES (?, ?) ON CONFLICT(revision) DO NOTHING")
                .execute(arguments: [revision, body])
            felt["notebook_revision"] = .string(revision)
            fields["felt"] = .object(felt)
            text = try JSONValue.object(fields).serialize(pretty: false)
        }
        let payload = retained ? "?" : "jsonb(?)"
        let insert = try db.cachedStatement(sql: "INSERT INTO detail (source, at, subject, kind, row, once) VALUES (?, ?, ?, ?, \(payload), ?)")
        try insert.execute(arguments: [detail.source, detail.at.timeIntervalSince1970, detail.subject, detail.kind, text, detail.once])
        return db.changesCount == 0 ? nil : db.lastInsertedRowID
    }

    public enum MaintenancePass: Sendable { case notDue, completed, deferred }

    @discardableResult
    public func maintainIfDue() -> MaintenancePass {
        let now = Date()
        guard now.timeIntervalSince(detailsForgottenAt) >= 6 * 3_600 else { return .notDue }
        detailsForgottenAt = now
        do {
            try forgetPastHorizon(now)
            return .completed
        } catch {
            Self.log("Detail past seven days was not pruned this time: %@", error.localizedDescription)
            return .deferred
        }
    }

    private func forgetPastHorizon(_ now: Date) throws {
        _ = try write(moved: { $0 }, changesLLMCalls: { _ in true }) { db -> [Experience] in
            let cutoff = now.addingTimeInterval(-Self.detailHorizon).timeIntervalSince1970
            let expired = try String.fetchAll(db, sql: "SELECT DISTINCT subject FROM detail WHERE at < ? AND source = ? AND kind = ?",
                arguments: [cutoff, Attention.detailSource, Self.readingKind])
            let moved = try Self.abandonReadings(expired, in: db)
            let marks = Self.retainedAttentionKinds.map { _ in "?" }.joined(separator: ",")
            var arguments: StatementArguments = [cutoff, Attention.detailSource]
            arguments += StatementArguments(Self.retainedAttentionKinds)
            try db.execute(sql: "DELETE FROM detail WHERE at < ? AND NOT (source = ? AND kind IN (\(marks)))", arguments: arguments)
            return moved
        }
    }

    public static func diskStorageOwner(dataRoot: URL) -> DiskStorageOwner {
        DiskStorageOwner(id: "experiences", plan: {
            DiskStorageOwner.Plan(owner: "experiences", roots: ["experiences"], policy: """
                The experience record is memory; Clean Up keeps it. Detail older than seven days is pruned at a quiet moment after \
                a turn, and the pages it held are written again before the file grows.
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

    package func withWritesHeld<T: Sendable>(_ body: @Sendable ([String: Data]) throws -> T) throws -> T {
        try body(replayFiles())
    }

    public nonisolated func offDiskSnapshot() throws -> DatabaseSnapshot {
        try recordedPool().makeSnapshot()
    }

    public static func exportOffDiskBackup(from record: DatabaseSnapshot, to destination: URL) throws {
        var configuration = Configuration()
        configuration.foreignKeysEnabled = false
        let copy = try DatabaseQueue(path: destination.path, configuration: configuration)
        let tables = ["experience", "event", "experience_address", "detail", "attention_notebook", "meeting", "served", "caught_up"]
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
                                                 Attention.batchVerdictKind, Attention.nightKind, Attention.promiseKind]
    static let detailColumns = """
        seq, source, at, subject, kind, CASE typeof(row) WHEN 'blob' THEN CASE WHEN \(detailJSONValid) THEN json(row) END ELSE row END AS row, once
        """
    static let detailJSONValid = "json_valid(row, 9)"
    static let detailConversation = """
        (CASE WHEN \(detailJSONValid) THEN json_extract(row,
            CASE WHEN source = 'trust' AND kind = 'consent' THEN '$.origin.session_id' ELSE '$.sessionId' END) END)
        """
    private static let weighedNode = """
        (CASE WHEN \(detailJSONValid) THEN CASE json_type(row, '$.node') WHEN 'text' THEN row ->> '$.node' END END)
        """
    static let beginning = "kind = 'tool.dispatch' AND (CASE WHEN json_valid(row, 5) THEN row ->> '$.payload.phase' END) IS 'begin'"
    static let closingDispatch = "kind = 'tool.dispatch' AND CASE WHEN json_valid(row, 5) THEN row ->> '$.payload.phase' END = 'end'"
    static let receiptID = "(row ->> '$.payload.receipt.id')"
    static let dispatchKey = dispatchKeyFor("row")
    private static func dispatchKeyFor(_ row: String) -> String {
        "(CASE WHEN json_valid(\(row), 5) THEN coalesce(\(row) ->> '$.payload.callID', \(row) ->> '$.payload.receipt.id') END)"
    }
    static let dispatchedAction = "(CASE WHEN json_valid(row, 5) THEN row ->> '$.payload.receipt.action' END)"
    private static let carriesOutTheCallAbove = """
        EXISTS (SELECT 1 FROM detail AS above WHERE above.subject = detail.subject AND above.source = detail.source
            AND above.kind = 'tool.dispatch' AND \(dispatchKey) = (CASE WHEN json_valid(detail.row, 5) THEN detail.row ->> '$.payload.parentId' END)
            AND \(dispatchedAction) = (CASE WHEN json_valid(detail.row, 5) THEN detail.row ->> '$.payload.receipt.action' END))
        """
    static let answerCauseKey = """
        (CASE WHEN json_valid(born) THEN CASE
            WHEN json_array_length(born, '$.cause') = 1 AND json_type(born, '$.cause[0]') = 'text'
                THEN json_extract(born, '$.cause[0]')
            WHEN json_array_length(born, '$.cause') > 0 THEN ''
        END END)
        """

    static let detailSchema = """
        CREATE TABLE IF NOT EXISTS attention_notebook (revision TEXT PRIMARY KEY, body TEXT NOT NULL) WITHOUT ROWID;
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
        DROP INDEX IF EXISTS detail_dispatch_key;
        CREATE INDEX IF NOT EXISTS detail_dispatch_call ON detail(\(dispatchKey), subject) WHERE kind = 'tool.dispatch';
        CREATE INDEX IF NOT EXISTS detail_dispatch_action ON detail(\(dispatchedAction), seq) WHERE kind = 'tool.dispatch';
        \(deedIndex)
        CREATE INDEX IF NOT EXISTS detail_at ON detail(at);
        CREATE UNIQUE INDEX IF NOT EXISTS detail_once ON detail(once) WHERE once IS NOT NULL;
        CREATE INDEX IF NOT EXISTS detail_unreadable ON detail(seq) WHERE NOT \(detailJSONValid);
        CREATE INDEX IF NOT EXISTS detail_conversation ON detail(\(detailConversation), seq);
        CREATE INDEX IF NOT EXISTS experience_kind_at ON experience(kind, at);
        CREATE INDEX IF NOT EXISTS experience_failed_at ON experience(at) WHERE \(failedAct);
        DROP INDEX IF EXISTS experience_transcript_message;
        CREATE INDEX IF NOT EXISTS experience_answer_cause ON experience(\(answerCauseKey)) WHERE kind = 'answer';
        CREATE INDEX IF NOT EXISTS experience_open_domain ON experience(
            CASE WHEN json_valid(born) THEN json_extract(born, '$.outcome.domain') END
        ) WHERE open;
        """
}
