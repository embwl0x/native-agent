import Foundation
import GRDB
import NativeAgentShared
// Blueprint: | `MemoryStorage+Presentation.swift` | Transactional adoption, settlement, publication and retirement of optional presentation choices |

extension MemoryStorage {
    private struct Legacy: Decodable {
        enum Outcome: String, Decodable { case kept, tookBack }
        let id: UUID?
        let origin: String?
        let landing: String
        let outcome: Outcome
    }

    private struct Reading {
        let owners: [String: UUID]
        let memories: [PresentationMemory]

        init(_ db: Database) throws {
            owners = try MemoryStorage.presentationOwners(db)
            memories = try MemoryStorage.memories(from: MemoryStorage.answers(db))
        }
    }

    private static func answers(_ db: Database, scope: String? = nil) throws -> [PresentationAnswer] {
        let rows = try Data.fetchAll(db, sql: scope == nil
            ? "SELECT answer FROM presentation_answers ORDER BY rowid"
            : "SELECT answer FROM presentation_answers WHERE scope = ? ORDER BY rowid",
            arguments: scope.map { StatementArguments([$0]) } ?? [])
        return try rows.map { try JSONDecoder().decode(PresentationAnswer.self, from: $0) }
    }

    private static func memories(from answers: [PresentationAnswer]) -> [PresentationMemory] {
        Dictionary(grouping: answers, by: \.choice).map { PresentationMemory(choice: $0.key, answers: $0.value) }
            .sorted { $0.id < $1.id }
    }

    static func presentationOwners(_ db: Database) throws -> [String: UUID] {
        var owners: [String: UUID] = [:]
        for row in try Row.fetchAll(db, sql: "SELECT * FROM presentation_owners") {
            let raw: String = try row.decode(forColumn: "replacement")
            guard let owner = UUID(uuidString: raw) else {
                throw MemoryStorageError.databaseUnavailable("A presentation memory has no readable owner.")
            }
            owners[try row.decode(forColumn: "choice_key")] = owner
        }
        return owners
    }

    private static func record(_ answer: PresentationAnswer, in db: Database, owners: [String: UUID]) throws {
        let choice = answer.choice
        try db.execute(sql: "INSERT OR IGNORE INTO presentation_receipts VALUES (?)", arguments: [answer.id.uuidString])
        guard db.changesCount > 0, answer.owner == choice.owner(in: owners) else { return }
        let prior = try answers(db, scope: choice.scope)
        let recent = Array((prior + [answer]).suffix(8))
        try db.execute(sql: "INSERT INTO presentation_answers VALUES (?, ?, ?, ?)",
                       arguments: [answer.id.uuidString, choice.scope, choice.key, try JSONEncoder().encode(answer)])
        if prior.count == 8 {
            try db.execute(sql: "DELETE FROM presentation_answers WHERE id = ?", arguments: [prior[0].id.uuidString])
        }
        let before = Set(memories(from: prior).filter(\.restrained).map(\.choice))
        let after = Set(memories(from: recent).filter(\.restrained).map(\.choice))
        for changed in before.symmetricDifference(after) {
            try db.execute(sql: "INSERT INTO presentation_changes VALUES (?, ?, ?, ?)",
                           arguments: [UUID().uuidString, changed.key, try JSONEncoder().encode(changed), after.contains(changed)])
        }
    }

    private static func adopt(_ db: Database, root: URL, owners: [String: UUID]) throws -> Bool {
        guard try Int.fetchOne(db, sql: "SELECT value FROM memory_metadata WHERE key = 'follow_adopted'") == nil else { return false }
        func legacy<T: Decodable>(_ path: String, empty: T) throws -> T {
            do { return try JSONDecoder().decode(T.self, from: Data(contentsOf: root.appendingPathComponent(path))) }
            catch let error as CocoaError where error.code == .fileReadNoSuchFile { return empty }
        }
        var history: [String: [Legacy]] = try legacy("mind/follow.json", empty: [:])
        let pending: [Legacy] = try legacy("follow-pending.json", empty: [])
        for (origin, reports) in Dictionary(grouping: pending, by: \.origin) {
            guard let origin, reports.allSatisfy({ $0.id != nil }) else {
                throw MemoryStorageError.databaseUnavailable("A pending window choice has no identity.")
            }
            let last = history[origin]?.last?.id
            let committed = reports.lastIndex { $0.id == last }
            history[origin, default: []].append(contentsOf: reports.dropFirst(committed.map { $0 + 1 } ?? 0))
        }
        for (origin, trials) in history {
            for trial in trials.filter({ $0.outcome == .tookBack }).suffix(8) {
                let choice = PresentationChoice.follow(origin: origin, landing: trial.landing)
                try record(.init(id: trial.id ?? UUID(), choice: choice, owner: choice.owner(in: [:]), tookBack: true),
                           in: db, owners: owners)
            }
        }
        try db.execute(sql: "INSERT INTO memory_metadata VALUES ('follow_adopted', 1)")
        return true
    }

    private func publish(_ reading: Reading?, through id: UUID? = nil) {
        guard let connection = presentationConnection, let publishPresentation else { return }
        presentationRead.write {
            guard let reading else {
                publishPresentation(.init(issue: "Presentation memories are unavailable.", connection: connection))
                return
            }
            publishPresentation(.init(leaves: Set(reading.memories.filter(\.restrained).map { $0.choice.key }),
                                      replacements: reading.owners, settledThrough: id, connection: connection))
        }
    }

    public func attachPresentation(connection: UUID, publish: @escaping @Sendable (SettingsFace.Window) -> Void) throws {
        presentationConnection = connection
        publishPresentation = publish
        try settlePresentation()
    }

    public func settlePresentation(through id: UUID? = nil) throws {
        do {
            let pending = try PresentationAnswer.pending(at: PresentationAnswer.journal(in: dataRoot))
            let (reading, adopted) = try dbPool.write { db in
                let owners = try Self.presentationOwners(db)
                let adopted = try Self.adopt(db, root: self.dataRoot, owners: owners)
                for answer in pending { try Self.record(answer, in: db, owners: owners) }
                if let id, try Int.fetchOne(db, sql: "SELECT 1 FROM presentation_receipts WHERE id = ?", arguments: [id.uuidString]) == nil {
                    throw MemoryStorageError.databaseUnavailable("The pending presentation choice is missing.")
                }
                return (try Reading(db), adopted)
            }
            publish(reading, through: pending.last?.id)
            guard adopted else { return }
        } catch {
            publish(nil)
            throw error
        }
        for name in ["mind/follow.json", "follow-pending.json"] {
            do { try FileManager.default.removeItem(at: dataRoot.appendingPathComponent(name)) }
            catch let error as CocoaError where error.code == .fileNoSuchFile {}
            catch { nativeLog("Retiring %@ failed: %@", name, error.localizedDescription) }
        }
    }

    public func presentationMemories() throws -> [PresentationMemory] {
        try dbPool.read { db in
            guard try Int.fetchOne(db, sql: "SELECT value FROM memory_metadata WHERE key = 'follow_adopted'") != nil else {
                throw MemoryStorageError.databaseUnavailable("I haven't finished reading my presentation choices.")
            }
            return try Self.memories(from: Self.answers(db))
        }
    }

    func forgetPresentation(id: String) throws -> Bool {
        let reading: Reading? = try dbPool.write { db in
            guard let memory = try Reading(db).memories.first(where: { $0.id == id }) else { return nil }
            try Self.replacePresentationOwner(memory.choice.key, with: UUID(), in: db)
            try db.execute(sql: "INSERT OR IGNORE INTO forgotten_memory_ids (record_id) VALUES (?)", arguments: [Self.contextRecordID(id)])
            return try Reading(db)
        }
        guard let reading else { return false }
        publish(reading)
        return true
    }

    static func replacePresentationOwner(_ key: String, with owner: UUID, in db: Database) throws {
        try db.execute(sql: "DELETE FROM presentation_answers WHERE choice_key = ?", arguments: [key])
        try db.execute(sql: "DELETE FROM presentation_changes WHERE choice_key = ?", arguments: [key])
        try db.execute(sql: "INSERT OR REPLACE INTO presentation_owners VALUES (?, ?)", arguments: [key, owner.uuidString])
    }
}

extension MemoryStorage {
    package struct PresentationChange: Sendable {
        package let id: String
        package let words: String
    }

    package func presentationChanges() throws -> [PresentationChange] {
        try dbPool.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM presentation_changes ORDER BY rowid").map { row in
                let choice = try JSONDecoder().decode(PresentationChoice.self, from: row.decode(forColumn: "choice"))
                let restrained: Bool = try row.decode(forColumn: "restrained")
                let words = PresentationMemory.words(choice, restrained: restrained)
                return PresentationChange(id: try row.decode(forColumn: "id"),
                    words: (restrained ? "I've learned from the user's choices. " : "I've let go of an earlier pattern. ") + words)
            }
        }
    }

    package func receivedPresentationChanges(_ changes: [PresentationChange]) throws {
        try dbPool.write { db in
            for change in changes {
                try db.execute(sql: "DELETE FROM presentation_changes WHERE id = ?", arguments: [change.id])
            }
        }
    }
}
