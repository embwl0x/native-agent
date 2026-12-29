import Foundation
@_exported import NativeAgentShared
import GRDB
import NativeAgentCore
import PersistenceCore
import Synchronization
// Blueprint: | `ExperienceStore.swift` | Experience actor, committed writes through the shared fold, delivery, observation and database setup |

public actor ExperienceStore {
    public enum Change: Codable, Sendable, Equatable {
        case cause(String)
        case evidence(Experience.Ref)
        case face(Experience.Face)
        case claim(Experience.Claim)
        case outcome(Experience.Outcome)
        case progress(String)
        case mailSummary(index: Int, text: String)
        case known(Experience.Known)
        case obligation(key: String, phase: ObligationPhase, attempt: String? = nil, evidence: Experience.Ref? = nil, to: String? = nil)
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
    private static let pending = Mutex([String: (token: UUID, task: Task<Void, Never>)]())
    static let log = ModuleLog(category: "Experiences")

    static func recordIdentity(_ dataRoot: URL, _ id: String) -> String {
        at(dataRoot).recordKey(id)
    }

    nonisolated private func recordKey(_ id: String) -> String { path.path + "#" + id }

    public static func at(_ dataRoot: URL) -> ExperienceStore {
        let path = dataRoot.appendingPathComponent("experiences/experiences.sqlite").standardizedFileURL
        return owners.withLock { owners in
            if let owner = owners[path] { return owner }
            let owner = ExperienceStore(path: path)
            owners[path] = owner
            return owner
        }
    }

    @discardableResult
    public static func record(_ dataRoot: URL, _ id: String, _ writes: [Write]) -> Task<Void, Never> {
        queued(dataRoot, Write.queues(id, writes)) { store in await store.commit(writes, queue: id) }
    }

    @discardableResult
    public static func record(_ dataRoot: URL, _ id: String,
                              _ write: @escaping @Sendable (ExperienceStore) async throws -> Void) -> Task<Void, Never> {
        queued(dataRoot, [id]) { store in
            await store.drainOwed()
            do { try await write(store) } catch let refused as LawError {
                log("experience write refused: %@", refused.localizedDescription)
            } catch {
                log("experience write failed: %@", error.localizedDescription)
            }
        }
    }

    @discardableResult
    public static func record(_ dataRoot: URL, _ id: String, made writes: @escaping @Sendable () async throws -> [Write]) -> Task<Void, Never> {
        queued(dataRoot, [id]) { store in
            do { await store.commit(try await writes(), queue: id) }
            catch { log("experience write could not be made: %@", error.localizedDescription) }
        }
    }

    static func queued(_ dataRoot: URL, _ ids: [String],
                       _ work: @escaping @Sendable (ExperienceStore) async -> Void) -> Task<Void, Never> {
        let store = at(dataRoot)
        let keys = ids.map { store.recordKey($0) }, token = UUID()
        return pending.withLock { tails in
            let previous = keys.compactMap { tails[$0]?.task }
            let task = Task.detached {
                for earlier in previous { await earlier.value }
                await work(store)
                pending.withLock { tails in
                    for key in keys where tails[key]?.token == token { tails[key] = nil }
                }
            }
            for key in keys { tails[key] = (token, task) }
            return task
        }
    }

    package static func beforeDelivery(_ dataRoot: URL, answer: String) async throws {
        let key = recordIdentity(dataRoot, answer)
        let settlement = pending.withLock { $0[key]?.task }
        await settlement?.value
        let store = at(dataRoot)
        await store.drainOwed()
        try await store.requireLandedWrites(queue: answer)
    }

    let path: URL
    var opened: DatabasePool?
    private let recorded = Mutex(Optional<(device: UInt64, inode: UInt64, pool: DatabasePool)>.none)
    let ready = Atomic(false)
    let held = Mutex(Held())
    let workPathIndex = WorkPathIndex()
    let servedAsks = Mutex([ServedAsks.Key: ServedAsks]())
    var detailsForgottenAt = Date.distantPast
    var owedWrites: [OwedWrite]?
    var volatile: [OwedWrite] = []
    var needsCompaction = false
    var unreadableJournal: String?
    var drainingOwed = false
    private var observers: [UUID: (cares: @Sendable (Experience) -> Bool, continuation: AsyncStream<Void>.Continuation)] = [:]
    private var addressees: [UUID: (to: String, continuation: AsyncStream<Experience>.Continuation)] = [:]
    private var rowObservers: [UUID: AsyncStream<Experience>.Continuation] = [:]
    public nonisolated static let processID = UUID().uuidString

    public func changes(emitInitial: Bool = true, of cares: @escaping @Sendable (Experience) -> Bool = { _ in true }) -> AsyncStream<Void> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            observers[id] = (cares, continuation)
            if emitInitial { continuation.yield(()) }
            continuation.onTermination = { _ in Task { await self.removeObserver(id) } }
        }
    }

    private func removeObserver(_ id: UUID) { observers[id] = nil }

    public func written(addressedTo to: String) -> AsyncStream<Experience> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .unbounded) { continuation in
            addressees[id] = (Experience.addressSpellings(to).current, continuation)
            continuation.onTermination = { _ in Task { await self.removeAddressee(id) } }
        }
    }

    private func removeAddressee(_ id: UUID) { addressees[id] = nil }

    package func rows() -> AsyncStream<Experience> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .unbounded) { continuation in
            rowObservers[id] = continuation
            continuation.onTermination = { _ in Task { await self.removeRowObserver(id) } }
        }
    }

    private func removeRowObserver(_ id: UUID) { rowObservers[id] = nil }

    func tell(_ rows: [Experience]) {
        for (cares, continuation) in observers.values where Moved.touches(rows, cares) { continuation.yield(()) }
        for row in rows {
            for (to, continuation) in addressees.values where row.addressedTo.contains(to) { continuation.yield(row) }
            for observer in rowObservers.values { observer.yield(row) }
        }
        NotificationCenter.default.post(Moved(rows: rows))
    }

    private init(path: URL) {
        self.path = path
    }

    @discardableResult
    public func begin(_ new: Experience, durable: Bool = false) throws -> Bool {
        try insertExperience(new, durable: durable) != nil
    }

    func insertExperience(_ new: Experience, durable: Bool) throws -> Experience? {
        try write(durable: durable, moved: { $0.map { [$0] } ?? [] }) { try Self.begin(new, in: $0) }
    }

    static func begin(_ new: Experience, in db: Database, requireExisting: Bool = false) throws -> Experience? {
        try begin(new, existing: original(new.id, in: db), in: db, requireExisting: requireExisting)
    }

    static func original(_ id: String, in db: Database) throws -> Experience? {
        guard let born = try String.fetchOne(db, sql: "SELECT born FROM experience WHERE id = ?", arguments: [id]) else { return nil }
        do { return try decoder.decode(Experience.self, from: Data(born.utf8)) }
        catch { throw UnreadableBirth(id: id, detail: decodeFailure(error)) }
    }

    static func begin(_ new: Experience, existing: Experience?, in db: Database, requireExisting: Bool = false) throws -> Experience? {
        var proposed = new
        proposed.outcome = try proposed.outcome?.checked(for: proposed.kind)
        proposed.normalizeAddresses()
        if var existing {
            existing.normalizeAddresses()
            if let was = existing.happening, let now = proposed.happening,
               was.once == now.once, was.kind == now.kind, was.door == now.door, was.subject == now.subject, was.who == now.who,
               was.route == now.route, was.reply == now.reply, was.peers == now.peers, was.elevated == now.elevated { return nil }
            (existing.at, proposed.at) = ("", "")
            (existing.sequence, proposed.sequence) = (nil, nil)
            if existing.kind == .heard, existing.attribution == nil || proposed.attribution == nil {
                proposed.attribution = existing.attribution
            }
            if existing.kind == .heard, existing.heardAccess == nil { proposed.heardAccess = nil }
            if existing.kind == .heard, existing.cause.isEmpty || proposed.cause.isEmpty { proposed.cause = existing.cause }
            guard existing == proposed else { throw LawError.reused(new.id) }
            return nil
        }
        guard !requireExisting else { throw LawError.unknown(new.id) }
        var born = proposed
        born.sequence = nil
        born.at = NativeTimestampFormat.fractionalZulu(Date())
        try db.execute(sql: "INSERT INTO experience (id, kind, at, born, open, updated_at) VALUES (?, ?, ?, ?, ?, ?)",
                       arguments: [born.id, born.kind.rawValue, born.at, try Self.json(born), born.isOpen, born.at])
        for address in born.addressedTo {
            try db.execute(sql: "INSERT INTO experience_address (experience_id, address, born_at) VALUES (?, ?, ?)",
                           arguments: [born.id, address, born.at])
        }
        (born.updatedAt, born.sequence) = (born.at, 0)
        return born
    }

    public func append(_ changes: [Change], to id: String, durable: Bool = false) throws {
        _ = try write(durable: durable, moved: { $0.map { [$0] } ?? [] }) { try Self.append(changes, to: id, in: $0) }
    }

    func reserveDelivery(_ id: String, _ door: Door, retrying: Bool) throws -> String? {
        let key = door.key
        return try write(moved: { $0.moved.map { [$0] } ?? [] }) { db -> (attempt: String?, moved: Experience?) in
            guard let current = try Self.fold(db, matching: "experience.id = ?", arguments: [id]).first,
                  ForPerson.acceptsReservations(current),
                  let owed = current.owes[key],
                  ForPerson.canReserveDelivery(owed.phase, retrying: retrying) else { return (nil, nil) }
            if owed.phase == .reserved {
                guard let attempt = owed.attempt, !attempt.isEmpty else {
                    throw ToolFailureError("Experience \(id)'s \(key) reservation has no attempt ID.", effects: .none, owner: "experiences:" + id)
                }
                return (attempt, nil)
            }
            let change = Change.obligation(key: key, phase: .reserved, attempt: UUID().uuidString.lowercased())
            let moved = try Self.append([change], to: id, from: current, in: db)
            return (moved?.owes[key]?.attempt, moved)
        }.attempt
    }

    static func append(_ changes: [Change], to id: String, in db: Database) throws -> Experience? {
        guard let current = try Self.fold(db, matching: "experience.id = ?", arguments: [id]).first else { throw LawError.unknown(id) }
        return try append(changes, to: id, from: current, in: db)
    }

    static func append(_ changes: [Change], to id: String, from experience: Experience, in db: Database,
                       at: String = NativeTimestampFormat.fractionalZulu(Date())) throws -> Experience? {
        var fold = RecordFold(experience)
        var moved = false
        for change in changes {
            if case .progress(let progress) = change, fold.experience.progress == progress { continue }
            guard try fold.apply(change, at: at) else { continue }
            try db.execute(sql: "INSERT INTO event (experience_id, at, event) VALUES (?, ?, ?)",
                           arguments: [id, at, try Self.json(change)])
            fold.experience.sequence = db.lastInsertedRowID
            moved = true
        }
        guard moved else { return nil }
        try db.execute(sql: "UPDATE experience SET open = ?, updated_at = ? WHERE id = ?", arguments: [fold.experience.isOpen, at, id])
        fold.experience.updatedAt = at
        return fold.experience
    }

    public nonisolated func recordedExperience(_ id: String) throws -> Experience? {
        do { return try readRecorded { try Self.fold($0, matching: "experience.id = ?", arguments: [id]).first } }
        catch CocoaError.fileReadNoSuchFile { return nil }
    }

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
                if cached != nil { held.withLock { $0.empty() } }
                var config = Configuration()
                config.readonly = true
                config.busyMode = .immediateError
                config.prepareDatabase { db in try db.execute(sql: "PRAGMA busy_timeout = 0; PRAGMA temp_store = MEMORY") }
                let pool = try DatabasePool(path: resolvedPath, configuration: config)
                cached = (device.uint64Value, inode.uint64Value, pool)
                return pool
            } catch {
                if cached != nil { held.withLock { $0.empty() } }
                cached = nil
                throw error
            }
        }
    }

    @concurrent public nonisolated func recordedExperiences(_ query: ExperienceQuery, rows: Bool = true,
                                    before: (at: String, rowid: Int64)? = nil, skip: Int = 0, byteBudget: Int? = nil, limit: Int = 20, history: Bool = false)
        async throws -> (tally: Tally, items: [Experience], unreadable: [Unreadable], places: [(id: String, at: String, rowid: Int64)], history: JSONValue?) {
        var (matching, arguments) = Self.conditions(query)
        if let before {
            matching += " AND (experience.at, experience.rowid) < (?, ?)"
            arguments += [before.at, before.rowid]
        }
        return try readRecorded { [matching, arguments] db in
            let tally = try Self.tally(of: query, matching: matching, arguments: arguments, in: db)
            guard rows else { return (tally, [], [], [], nil) }
            var pageArguments = arguments
            pageArguments += [max(0, limit), max(0, skip)]
            var places: [(id: String, at: String, rowid: Int64)] = [], bytes = 0
            let candidates = try Row.fetchCursor(db, sql: """
                SELECT experience.id AS id, experience.at AS at, experience.rowid AS rowid, octet_length(experience.born)
                    + coalesce((SELECT sum(octet_length(event.event)) FROM event WHERE event.experience_id = experience.id), 0) AS bytes
                FROM experience WHERE \(matching) ORDER BY experience.at DESC, experience.rowid DESC LIMIT ? OFFSET ?
                """, arguments: pageArguments)
            while let candidate = try candidates.next() {
                bytes += candidate["bytes"] as Int? ?? 0
                if let byteBudget, bytes > byteBudget, !places.isEmpty { break }
                places.append((id: candidate["id"], at: candidate["at"], rowid: candidate["rowid"]))
            }
            let ids = String(decoding: try JSONEncoder().encode(places.map { $0.id }), as: UTF8.self)
            let page = try Self.foldReadable(db, matching: "experience.id IN (SELECT value FROM json_each(?))", arguments: [ids],
                                             order: "experience.at DESC, experience.rowid DESC",
                                             view: history && query.id != nil ? .history : .records)
            return (tally, page.experiences, page.unreadable, places, query.id.flatMap { page.histories[$0] })
        }
    }

    public nonisolated func drained() async {
        while true {
            let queued = Self.pending.withLock { tails in tails.filter { $0.key.hasPrefix(path.path + "#") }.map(\.value.task) }
            guard !queued.isEmpty else { return }
            for write in queued { await write.value }
        }
    }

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
            try db.execute(sql: Self.meetingSchema)
            try Self.prepareServed(in: db)
            try db.execute(sql: Self.caughtUpSchema)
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
                    DROP INDEX IF EXISTS experience_answer_change;
                    """)
            }
            if try Int64.fetchOne(db, sql: "PRAGMA user_version") == 0 {
                for id in try String.fetchAll(db, sql: """
                    SELECT id FROM experience WHERE open AND CASE WHEN json_valid(born) THEN json_type(born, '$.owes.repair') END = 'object'
                    """) {
                    do { _ = try Self.append([.letGo(key: "repair", reason: .abandoned)], to: id, in: db) }
                    catch let unreadable where !(unreadable is DatabaseError) {
                        Self.log("experience %@ kept as it is: %@", id, unreadable.localizedDescription)
                    }
                }
                try db.execute(sql: "PRAGMA user_version = 1")
            }
            if try Int64.fetchOne(db, sql: "PRAGMA user_version") == 1 {
                try db.execute(sql: "UPDATE meeting SET epoch = '' WHERE vector IS NOT NULL AND audience LIKE 'peer:%'; PRAGMA user_version = 2")
            }
            if try Int64.fetchOne(db, sql: "PRAGMA user_version") == 2 {
                try db.execute(sql: Self.caughtUpSeed)
                try db.execute(sql: "PRAGMA user_version = 3")
            }
        }
        committed()
        do { try pool.writeWithoutTransaction { try $0.execute(sql: "PRAGMA optimize=0x10002") } }
        catch { Self.log("experience planner statistics unavailable: %@", error.localizedDescription) }
        opened = pool
        drainOwed()
        ready.store(true, ordering: .releasing)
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
