import Foundation
@_exported import NativeAgentShared
import GRDB
import NativeAgentCore
import PersistenceCore
import Synchronization
// Blueprint: | `ExperienceStore.swift` | Experience actor, committed writes and delivery, observation and database setup |

/// Keep births and changes in one experience store, validating each transaction through the same law.
/// Read collection births and ordered events together so projections use one observation.
public actor ExperienceStore {
    public enum Change: Codable, Sendable, Equatable {
        case cause(String)
        case evidence(Experience.Ref)
        case face(Experience.Face)
        case claim(Experience.Claim)
        case outcome(Experience.Outcome)
        case progress(String)
        case obligation(key: String, phase: ObligationPhase, attempt: String? = nil, evidence: Experience.Ref? = nil)
        /// Giving up outstanding work cannot alter already-settled obligations.
        case letGo(key: String, reason: ObligationPhase.LetGo)
    }

    public enum LawError: Error, LocalizedError {
        case reused(String)
        case unknown(String)
        case secondOutcome(String)
        case unknownObligation(String, String)
        case refusedStep(String, String, ObligationPhase, ObligationPhase)
        case otherAttempt(String, String)
        case unreadable(String, Int64, String)

        public var errorDescription: String? {
            switch self {
            case .reused(let id): "Experience \(id) was already written with different content; mint a new id."
            case .unknown(let id): "No experience \(id); its owner must write it before anything appends to it."
            case .secondOutcome(let id): "Experience \(id) already has a different outcome; an experience has one."
            case .unknownObligation(let id, let key): "Experience \(id) owes nothing named \(key); obligations are declared by its owner."
            case .refusedStep(let id, let key, let from, let to):
                "Experience \(id)'s \(key) cannot move from \(from.rawValue) to \(to.rawValue)."
            case .otherAttempt(let id, let key): "Experience \(id)'s \(key) belongs to another attempt."
            case .unreadable(let id, let seq, let cause): "Experience \(id)'s event \(seq) is unreadable: \(cause)."
            }
        }
    }

    private static let owners = Mutex([URL: ExperienceStore]())
    /// Order writes per experience without making unrelated experiences wait.
    private static let pending = Mutex([String: (token: UUID, task: Task<Void, Never>)]())
    private static let log = ModuleLog(category: "Experiences")

    static func recordIdentity(_ dataRoot: URL, _ id: String) -> String {
        at(dataRoot).path.path + "#" + id
    }

    public static func at(_ dataRoot: URL) -> ExperienceStore {
        let path = dataRoot.appendingPathComponent("experiences/experiences.sqlite").standardizedFileURL
        return owners.withLock { owners in
            if let owner = owners[path] { return owner }
            let owner = ExperienceStore(path: path)
            owners[path] = owner
            return owner
        }
    }

    /// Queue records per experience without retry; only persistence failures create gaps.
    /// Join recording and gap accounting before retiring work so recording itself never throws into the producing result.
    @discardableResult
    public static func record(_ dataRoot: URL, _ id: String,
                              _ write: @escaping @Sendable (ExperienceStore) async throws -> Void) -> Task<Void, Never> {
        let store = at(dataRoot)
        let key = recordIdentity(dataRoot, id), token = UUID()
        return pending.withLock { tails in
            let previous = tails[key]?.task
            let task = Task.detached {
                await previous?.value
                do { try await write(store) } catch let refused as LawError {
                    log("experience write refused: %@", refused.localizedDescription)
                } catch {
                    log("experience write failed: %@", error.localizedDescription)
                }
                pending.withLock { if $0[key]?.token == token { $0[key] = nil } }
            }
            tails[key] = (token, task)
            return task
        }
    }

    let path: URL
    var opened: DatabasePool?
    private let recorded = Mutex(Optional<(device: UInt64, inode: UInt64, pool: DatabasePool)>.none)
    var detailsForgottenAt = Date.distantPast
    struct ProjectionStamps: Equatable, Sendable {
        let db: SnapshotTailOpLog.FileStamp
        let wal: SnapshotTailOpLog.FileStamp
    }

    struct ThinkingWatermark: Equatable, Sendable {
        let poolID: ObjectIdentifier
        let generation: UInt64
    }

    struct ExperienceCirculation {
        let poolID: ObjectIdentifier
        let generation: UInt64
        var stamps: ProjectionStamps
        let projection: [Experience]
        let open: [Experience]
        let openByKind: [Experience.Kind: [Experience]]
        let openByBornClaim: [String: [Experience]]
        let openByBornDomain: [String: [Experience]]
        let byID: [String: Experience]
        let unreadable: [Unreadable]
    }

    struct CachedBirth {
        let poolID: ObjectIdentifier
        var stamps: ProjectionStamps
        let after: Date
        let rows: Folded
    }

    var experienceGeneration: UInt64 = 0
    var llmCallGeneration: UInt64 = 0
    var llmCallPoolID: ObjectIdentifier?
    var llmCallStamps: ProjectionStamps?
    var writerDataVersion: Int64?
    var cachedCirculation: ExperienceCirculation?
    var cachedBirths: [[Experience.Kind]: [Int: CachedBirth]] = [:]
    private(set) var gap: String?
    private var observers: [UUID: AsyncStream<Void>.Continuation] = [:]
    private var addressees: [UUID: (to: String, continuation: AsyncStream<Experience>.Continuation)] = [:]
    public nonisolated static let processID = UUID().uuidString

    public func changes() -> AsyncStream<Void> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            observers[id] = continuation
            continuation.yield(())
            continuation.onTermination = { _ in Task { await self.removeObserver(id) } }
        }
    }

    private func removeObserver(_ id: UUID) { observers[id] = nil }

    /// Every experience addressed to `to`, as it stands after each committed birth or change: what an owner reading "everything for the user" (or for
    /// a conversation) keeps in memory, fed at the write instead of read back.
    public func written(addressedTo to: String) -> AsyncStream<Experience> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .unbounded) { continuation in
            addressees[id] = (Experience.addressSpellings(to).current, continuation)
            continuation.onTermination = { _ in Task { await self.removeAddressee(id) } }
        }
    }

    private func removeAddressee(_ id: UUID) { addressees[id] = nil }
    private func wrote(_ experience: Experience) {
        for (to, continuation) in addressees.values where experience.addressedTo.contains(to) { continuation.yield(experience) }
    }

    /// The newest `limit` experiences addressed to `to` born after `after`, returned oldest first: the one launch read of an owner that then
    /// follows `written`.
    public func addressed(to: String, after: Date, limit: Int) throws -> [Experience] {
        let address = Experience.addressSpellings(to)
        return try database().read {
            try Self.fold($0, matching: """
                experience.id IN (SELECT DISTINCT experience_id FROM experience_address
                                  WHERE (address IN (?, ?) OR address IS NULL) AND born_at > ? ORDER BY born_at DESC, rowid LIMIT ?)
                """, arguments: [address.current, address.earlier, NativeTimestampFormat.fractionalZulu(after), max(0, limit)],
                order: "experience.at, experience.rowid")
        }
    }
    private func changed() { for observer in observers.values { observer.yield(()) } }
    func committed() { guard gap != nil else { return }; gap = nil; changed() }
    func invalidateExperienceState() {
        experienceGeneration &+= 1
        llmCallGeneration &+= 1
        llmCallPoolID = nil
        llmCallStamps = nil
        cachedCirculation = nil
        cachedBirths.removeAll()
        writerDataVersion = nil
    }

    func thinkingWatermark() -> ThinkingWatermark? {
        guard gap == nil, let pool = opened,
              let stamps = Self.projectionStamps(at: path),
              llmCallPoolID == ObjectIdentifier(pool),
              llmCallStamps == stamps else { return nil }
        return ThinkingWatermark(poolID: ObjectIdentifier(pool), generation: llmCallGeneration)
    }

    func recordThinkingWatermark(
        pool: DatabasePool,
        generationBefore: UInt64,
        preStamps: ProjectionStamps?
    ) -> ThinkingWatermark? {
        guard gap == nil, opened === pool, llmCallGeneration == generationBefore,
              let preStamps, let postStamps = Self.projectionStamps(at: path), postStamps == preStamps else { return nil }
        let poolID = ObjectIdentifier(pool)
        llmCallPoolID = poolID
        llmCallStamps = preStamps
        return ThinkingWatermark(poolID: poolID, generation: generationBefore)
    }

    func finishCommittedWrite(
        poolID: ObjectIdentifier,
        changesExperiences: Bool,
        changesLLMCalls: Bool,
        evictBirthKinds: Set<Experience.Kind>?,
        preStamps: ProjectionStamps?,
        postStamps: ProjectionStamps?,
        dataVersionBefore: Int64?,
        dataVersionAfter: Int64?
    ) {
        let versionMatches = dataVersionBefore != nil
            && dataVersionBefore == dataVersionAfter
            && writerDataVersion.map { $0 == dataVersionBefore } ?? true
        writerDataVersion = dataVersionAfter
        let canForward = versionMatches && preStamps != nil && postStamps != nil
        if changesExperiences {
            experienceGeneration &+= 1
            cachedCirculation = nil
        } else if canForward, let pre = preStamps, let post = postStamps,
                  var circulation = cachedCirculation,
                  circulation.poolID == poolID,
                  circulation.stamps == pre {
            circulation.stamps = post
            cachedCirculation = circulation
        } else {
            cachedCirculation = nil
        }
        if changesLLMCalls {
            llmCallGeneration &+= 1
            llmCallPoolID = nil
            llmCallStamps = nil
        } else if canForward, let pre = preStamps, let post = postStamps,
                  llmCallPoolID == poolID,
                  llmCallStamps == pre {
            llmCallStamps = post
        } else {
            llmCallGeneration &+= 1
            llmCallPoolID = nil
            llmCallStamps = nil
        }
        if let evictBirthKinds {
            if !evictBirthKinds.isEmpty {
                cachedBirths = cachedBirths.filter { evictBirthKinds.isDisjoint(with: $0.key) }
            }
            if canForward, let pre = preStamps, let post = postStamps {
                var forwarded: [[Experience.Kind]: [Int: CachedBirth]] = [:]
                for (kinds, byLimit) in cachedBirths {
                    var updated: [Int: CachedBirth] = [:]
                    for (limit, entry) in byLimit where entry.poolID == poolID && entry.stamps == pre {
                        var next = entry
                        next.stamps = post
                        updated[limit] = next
                    }
                    if !updated.isEmpty { forwarded[kinds] = updated }
                }
                cachedBirths = forwarded
            } else {
                cachedBirths.removeAll()
            }
        } else {
            cachedBirths.removeAll()
        }
        committed()
    }

    func failed(_ error: DatabaseError) {
        invalidateExperienceState()
        guard gap != error.localizedDescription else { return }
        gap = error.localizedDescription
        changed()
    }

    private init(path: URL) {
        self.path = path
    }

    @discardableResult
    public func begin(_ new: Experience, durable: Bool = false) throws -> Bool {
        let inserted = try write(durable: durable, affectedBirthKinds: { $0.map { [$0.kind] } ?? [] }) { db -> Experience? in
            var proposed = new
            proposed.normalizeAddresses()
            if let born = try String.fetchOne(db, sql: "SELECT born FROM experience WHERE id = ?", arguments: [new.id]) {
                var existing = try Self.decoder.decode(Experience.self, from: Data(born.utf8))
                existing.normalizeAddresses()
                // One happening per key (`Happening.once`): a second post from the same door about the same subject, owed to the same place
                // with the same authority, is that happening, whatever it read this time. What it carried the first time stands. A different
                // door, subject, destination or authority under one key is a reused id, refused below so the change is never dropped unseen.
                if let was = existing.happening, let now = proposed.happening,
                   was.once == now.once, was.kind == now.kind, was.door == now.door, was.subject == now.subject, was.who == now.who,
                   was.route == now.route, was.reply == now.reply, was.peers == now.peers, was.elevated == now.elevated { return nil }
                (existing.at, proposed.at) = ("", "")
                (existing.sequence, proposed.sequence) = (nil, nil)
                guard existing == proposed else { throw LawError.reused(new.id) }
                return nil
            }
            var born = proposed
            born.sequence = nil
            born.at = NativeTimestampFormat.fractionalZulu(Date())
            try db.execute(sql: "INSERT INTO experience (id, kind, at, born, open, updated_at) VALUES (?, ?, ?, ?, ?, ?)",
                           arguments: [born.id, born.kind.rawValue, born.at, try Self.json(born), born.isOpen, born.at])
            for address in born.addressedTo {
                try db.execute(sql: "INSERT INTO experience_address (experience_id, address, born_at) VALUES (?, ?, ?)",
                               arguments: [born.id, address, born.at])
            }
            if born.kind == .answer, !born.addressedTo.isEmpty { try Self.indexSpoken(db, id: born.id) }
            return born
        }
        guard let inserted else { return false }
        changed()
        var published = inserted
        published.updatedAt = inserted.at
        published.sequence = 0
        wrote(published)
        return true
    }

    public func append(_ changes: [Change], to id: String, durable: Bool = false) throws {
        let moved = try write(durable: durable, affectedBirthKinds: { $0.map { [$0.kind] } ?? [] }) { try Self.append(changes, to: id, in: $0) }
        guard let moved else { return }
        changed()
        wrote(moved)
    }

    static func append(_ changes: [Change], to id: String, in db: Database) throws -> Experience? {
        guard var current = try Self.fold(db, matching: "experience.id = ?", arguments: [id]).first else { throw LawError.unknown(id) }
        let at = NativeTimestampFormat.fractionalZulu(Date())
        var moved = false
        for change in changes {
            if case .progress(let progress) = change, current.progress == progress { continue }
            guard try Self.apply(change, to: &current) else { continue }
            try db.execute(sql: "INSERT INTO event (experience_id, at, event) VALUES (?, ?, ?)",
                           arguments: [id, at, try Self.json(change)])
            current.sequence = db.lastInsertedRowID
            moved = true
        }
        guard moved else { return nil }
        try db.execute(sql: "UPDATE experience SET open = ?, updated_at = ? WHERE id = ?", arguments: [current.isOpen, at, id])
        if current.kind == .answer, !current.addressedTo.isEmpty { try Self.indexSpoken(db, id: id) }
        current.updatedAt = at
        return current
    }

    package func settleRepairsIfOlder(operation: String, olderThan healthyAt: Date, evidence: Experience.Ref) async throws -> Bool {
        await drained()
        guard gap == nil else { return false }
        let completionSecond = Date(timeIntervalSince1970: floor(healthyAt.timeIntervalSince1970))
        var settled: [Experience] = []
        let accepted: Bool
        do {
            accepted = try write(durable: true) { db in
                _ = try Self.projectionRows(db)
                let candidates = try Self.open(claiming: RepairDebt.settlingLines(operation), in: db).filter {
                    $0.owes["repair"]?.phase.isSettled == false && RepairDebt($0).isSettled(by: operation)
                }
                for owed in candidates {
                    guard let born = NativeTimestampFormat.parseISO8601FractionalFirst(owed.at),
                          let updated = NativeTimestampFormat.parseISO8601FractionalFirst(owed.updatedAt ?? owed.at),
                          max(born, updated) < completionSecond else { return false }
                }
                let acceptance = Change.obligation(key: "repair", phase: .accepted, evidence: evidence)
                settled = try candidates.compactMap { try Self.append([acceptance], to: $0.id, in: db) }
                return true
            }
        } catch DetailError.fullSyncCleanup(committed: true, transaction: _, cleanup: _) {
            accepted = false
        }
        if !settled.isEmpty { changed() }
        for experience in settled { wrote(experience) }
        return accepted
    }

    /// The terminal record and all member projections commit together. Stop leaves owed happenings owed.
    func finishAttentionBatch(_ batch: Attention.Batch, end: Attention.BatchEnd) throws {
        let detail = Detail(source: Attention.detailSource, at: Date(), subject: batch.route, kind: Attention.batchEndKind,
            row: try Self.encoder.encode(end), once: Attention.batchEndKind + ":" + batch.deliveryID)
        guard detail.row.count <= Self.maxRowBytes else { throw DetailError.tooLarge(detail.kind, detail.row.count) }
        let moved = try write { db -> [Experience] in
            guard let row = try Row.fetchOne(db, sql: "SELECT \(Self.detailColumns) FROM detail WHERE once = ?", arguments: [batch.deliveryID]),
                  row["source"] as String == Attention.detailSource, row["kind"] as String == Attention.batchKind,
                  row["subject"] as String == batch.route,
                  try Self.decoder.decode(Attention.Batch.self, from: Data((row["row"] as String).utf8)) == batch,
                  end.deliveryID == batch.deliveryID else { throw LawError.reused(batch.deliveryID) }
            if let row = try Row.fetchOne(db, sql: "SELECT \(Self.detailColumns) FROM detail WHERE once = ?", arguments: [detail.once]) {
                guard try Self.decoder.decode(Attention.BatchEnd.self, from: Data((row["row"] as String).utf8)) == end else {
                    throw LawError.secondOutcome(batch.deliveryID)
                }
            }
            var moved: [Experience] = []
            for id in batch.members {
                guard let member = try Self.fold(db, matching: "experience.id = ?", arguments: [id]).first,
                      let happening = member.happening, (happening.route ?? Attention.stream) == batch.route,
                      let obligation = member.owes[happening.destination] else { throw LawError.unknown(id) }
                guard end.status == .completed, !obligation.phase.isSettled else { continue }
                if let settled = try Self.append([.obligation(key: happening.destination, phase: .accepted,
                    attempt: obligation.attempt, evidence: end.evidence)], to: id, in: db) { moved.append(settled) }
            }
            _ = try Self.insert(detail, db)
            return moved
        }
        if !moved.isEmpty { changed() }
        for member in moved { wrote(member) }
    }

    public func experience(_ id: String) throws -> Experience? {
        let pool = try database()
        let poolID = ObjectIdentifier(pool)
        if let cached = cachedCirculationIfValid(poolID: poolID, generation: experienceGeneration, stamps: Self.projectionStamps(at: path)),
           cached.unreadable.isEmpty, let hit = cached.byID[id] {
            return hit
        }
        return try pool.read { try Self.fold($0, matching: "experience.id = ?", arguments: [id]).first }
    }

    public nonisolated func recordedExperience(_ id: String) throws -> Experience? {
        do { return try readRecorded { try Self.fold($0, matching: "experience.id = ?", arguments: [id]).first } }
        catch CocoaError.fileReadNoSuchFile { return nil }
    }

    /// Committed history is read without initializing storage or entering its write connection.
    nonisolated func readRecorded<T>(_ body: (Database) throws -> T) throws -> T {
        try recordedPool().read(body)
    }

    nonisolated func recordedPool() throws -> DatabasePool {
        try recorded.withLock { cached -> DatabasePool in
            do {
                let resolvedPath = path.resolvingSymlinksInPath().path
                let attributes = try FileManager.default.attributesOfItem(atPath: resolvedPath)
                guard let device = attributes[.systemNumber] as? NSNumber,
                      let inode = attributes[.systemFileNumber] as? NSNumber else {
                    throw CocoaError(.fileReadUnknown, userInfo: [NSFilePathErrorKey: resolvedPath])
                }
                if let cached, cached.device == device.uint64Value, cached.inode == inode.uint64Value {
                    return cached.pool
                }
                var config = Configuration()
                config.readonly = true
                config.busyMode = .immediateError
                config.prepareDatabase { db in try db.execute(sql: "PRAGMA busy_timeout = 0; PRAGMA temp_store = MEMORY") }
                let pool = try DatabasePool(path: resolvedPath, configuration: config)
                cached = (device.uint64Value, inode.uint64Value, pool)
                return pool
            } catch {
                cached = nil
                throw error
            }
        }
    }

    /// The count and newest births share one committed snapshot; each birth is folded through the owner's event law. A record that will not fold
    /// is named in `unreadable` and the rest are returned.
    public func recordedExperiences(id: String? = nil, idPrefix: String? = nil, kind: Experience.Kind? = nil,
                                    openOnly: Bool = false, conversation: String? = nil,
                                    limit: Int = 20) throws -> (total: Int, items: [Experience], unreadable: [Unreadable]) {
        var clauses: [String] = [], arguments = StatementArguments()
        if let id { clauses.append("experience.id = ?"); arguments += [id] }
        if let idPrefix {
            clauses.append("substr(experience.id, 1, length(?)) = ?")
            arguments += [idPrefix, idPrefix]
        }
        if let kind { clauses.append("experience.kind = ?"); arguments += [kind.rawValue] }
        if openOnly { clauses.append("experience.open") }
        if let conversation {
            let address = "conversation:" + conversation
            clauses.append("""
                (EXISTS (SELECT 1 FROM json_each(CASE WHEN json_valid(experience.born)
                                THEN experience.born END, '$.addressedTo') AS address
                            WHERE address.type = 'text' AND address.value = ?)
                 OR EXISTS (SELECT 1 FROM json_each(CASE WHEN json_valid(experience.born)
                                AND json_type(experience.born, '$.owes') = 'object'
                                THEN experience.born ELSE '{}' END, '$.owes') AS owe
                            WHERE owe.type = 'object' AND json_extract(owe.value, '$.to') = ?)
                 OR EXISTS (SELECT 1 FROM json_each(CASE WHEN json_valid(experience.born)
                                AND json_type(experience.born, '$.evidence') = 'array'
                                THEN experience.born ELSE '{}' END, '$.evidence') AS ev
                            WHERE ev.type = 'object' AND json_extract(ev.value, '$.source') = 'conversation'
                              AND json_extract(ev.value, '$.id') = ?)
                 OR EXISTS (SELECT 1 FROM event WHERE event.experience_id = experience.id AND json_valid(event.event)
                              AND json_extract(event.event, '$.evidence._0.source') = 'conversation'
                              AND json_extract(event.event, '$.evidence._0.id') = ?))
                """)
            arguments += [address, address, conversation, conversation]
        }
        let matching = clauses.isEmpty ? "1" : clauses.joined(separator: " AND ")
        return try readRecorded { db in
            guard let total = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM experience WHERE \(matching)", arguments: arguments) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            var pageArguments = arguments
            pageArguments += [max(0, limit)]
            let page = try Self.foldReadable(db, matching: """
                experience.id IN (SELECT experience.id FROM experience WHERE \(matching)
                                  ORDER BY experience.at DESC, experience.rowid DESC LIMIT ?)
                """, arguments: pageArguments, order: "experience.at DESC, experience.rowid DESC")
            return (total, page.experiences, page.unreadable)
        }
    }


    /// Drain queued writes before reading newly issued IDs so the owner observes its own recorded work.
    public func drained() async {
        while true {
            let queued = Self.pending.withLock { tails in tails.filter { $0.key.hasPrefix(path.path + "#") }.map(\.value.task) }
            guard !queued.isEmpty else { return }
            for write in queued { await write.value }
        }
    }



    /// Create the bounded WAL store in an owner-only folder so sidecars stay private from their first byte.
    func database() throws -> DatabasePool {
        if let opened { return opened }
        let newStore: Bool
        do {
            _ = try FileManager.default.attributesOfItem(atPath: path.path)
            newStore = false
        } catch CocoaError.fileReadNoSuchFile { newStore = true }
        let folder = path.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: NSNumber(value: Int16(0o700))])
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: Int16(0o700))], ofItemAtPath: folder.path)
        var config = Configuration()
        config.foreignKeysEnabled = true
        config.busyMode = .immediateError
        // A written terminal must survive a power loss before its turn's restart checkpoint goes.
        config.prepareDatabase { db in try db.execute(sql: "PRAGMA journal_size_limit = 4194304; PRAGMA synchronous = FULL; PRAGMA temp_store = MEMORY") }
        let pool = try DatabasePool(path: path.path, configuration: config)
        try pool.write { db in
            if try db.tableExists("experience") {
                let columns = Set(try db.columns(in: "experience").map(\.name))
                guard columns.isSuperset(of: ["id", "kind", "at", "born", "open", "updated_at"]),
                      try db.tableExists("event") else {
                    throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: path.path])
                }
            } else {
                guard newStore else {
                    throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: path.path])
                }
                try db.execute(sql: """
                    CREATE TABLE experience (id TEXT PRIMARY KEY NOT NULL, kind TEXT NOT NULL, at TEXT NOT NULL,
                                             born TEXT NOT NULL, open INTEGER NOT NULL, updated_at TEXT NOT NULL);
                    CREATE INDEX experience_open ON experience(at) WHERE open;
                    CREATE INDEX experience_recent ON experience(updated_at DESC);
                    CREATE TABLE event (seq INTEGER PRIMARY KEY AUTOINCREMENT,
                                        experience_id TEXT NOT NULL REFERENCES experience(id),
                                        at TEXT NOT NULL, event TEXT NOT NULL);
                    CREATE INDEX event_experience ON event(experience_id, seq);
                    """)
            }
            try db.execute(sql: Self.detailSchema)
            if try !db.tableExists("experience_address") {
                try db.execute(sql: """
                    CREATE TABLE experience_address (experience_id TEXT NOT NULL REFERENCES experience(id), address TEXT,
                                                     born_at TEXT NOT NULL, boundary_at REAL, spoken_error TEXT);
                    INSERT INTO experience_address (experience_id, address, born_at)
                    SELECT e.id, a.value, e.at FROM experience e
                    LEFT JOIN json_each(CASE WHEN json_valid(e.born) THEN e.born END, '$.addressedTo') a
                    WHERE typeof(a.value) = 'text' OR NOT json_valid(e.born)
                    ORDER BY e.rowid, a.id;
                    CREATE INDEX experience_address_birth ON experience_address(address, born_at DESC);
                    CREATE INDEX experience_address_id ON experience_address(experience_id);
                    CREATE INDEX experience_address_spoken ON experience_address(address, boundary_at DESC) WHERE spoken_error IS NULL AND boundary_at IS NOT NULL;
                    CREATE INDEX experience_address_error ON experience_address(address) WHERE spoken_error IS NOT NULL;
                    DROP INDEX IF EXISTS experience_answer_change;
                    """)
                let answers = try String.fetchCursor(db, sql: """
                    SELECT id FROM experience WHERE kind = 'answer' AND EXISTS (
                        SELECT 1 FROM experience_address WHERE experience_id = experience.id)
                    """)
                while let id = try answers.next() { try Self.indexSpoken(db, id: id) }
            }
        }
        committed()
        // Planner statistics improve reads but are not required for record correctness.
        do { try pool.writeWithoutTransaction { try $0.execute(sql: "PRAGMA optimize=0x10002") } }
        catch { Self.log("experience planner statistics unavailable: %@", error.localizedDescription) }
        do {
            writerDataVersion = try pool.writeWithoutTransaction { try Int64.fetchOne($0, sql: "PRAGMA data_version") }
        } catch {
            writerDataVersion = nil
        }
        opened = pool
        return pool
    }

    static let decoder = JSONDecoder()
    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    private static func json<T: Encodable>(_ value: T) throws -> String {
        String(decoding: try encoder.encode(value), as: UTF8.self)
    }
}
