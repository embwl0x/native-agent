import Darwin
import DeskCore
import Foundation
import GRDB
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MemoryStorage+SelfInMind.swift` | The self held in mind: its rows, the one change as one transaction, and the earlier form's documents arriving once |

extension MemoryStorage {
    public func selfInMind(persona: String? = nil, document: String? = nil) async throws -> [SelfInMind.Part] {
        try await dbPool.read { db in try Self.presentSelf(in: db, persona: persona, document: document) }
    }

    public func selfPersonas() async throws -> [String] {
        try await dbPool.read { db in
            try String.fetchAll(db, sql: "SELECT DISTINCT persona FROM self_in_mind WHERE left_at IS NULL ORDER BY persona")
        }
    }

    public func selfArrived(origin: String) async throws -> Bool {
        try await dbPool.read { db in
            try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM self_in_mind WHERE origin = ?)", arguments: [origin]) ?? false
        }
    }

    public func selfText(document: String, persona: String = SelfInMind.canonical) async throws -> String? {
        SelfInMind.text(try await selfInMind(persona: persona, document: document))
    }

    public func selfChangedAt(document: String, persona: String = SelfInMind.canonical) async throws -> String? {
        try await dbPool.read { db in
            try String.fetchOne(
                db, sql: """
                    SELECT MAX(MAX(arrived_at, COALESCE(left_at, arrived_at))) FROM self_in_mind
                    WHERE persona = ? AND document = ?
                    """,
                arguments: [persona, document])
        }
    }

    public func selfPassages(document: String, persona: String = SelfInMind.canonical) async throws -> [PersonaDocSpec.Passage] {
        try await dbPool.read { db in
            let present = try Self.presentSelf(in: db, persona: persona, document: document)
                .map { PersonaDocSpec.Passage(name: TextPassages.name($0.text), by: $0.author.rawValue, at: $0.arrivedAt) }
            let left = try Row.fetchAll(db, sql: """
                SELECT text, COALESCE(left_by, author) AS left_by, left_at FROM self_in_mind
                WHERE persona = ? AND document = ? AND left_at IS NOT NULL ORDER BY left_at DESC LIMIT 200
                """, arguments: [persona, document])
                .map { PersonaDocSpec.Passage(name: TextPassages.name($0["text"]), by: $0["left_by"], at: $0["left_at"], gone: true) }
            return present + left
        }
    }

    package static func selfInBackup(at database: URL) throws -> [SelfInMind.Part] {
        var configuration = Configuration()
        configuration.readonly = true
        let queue = try DatabaseQueue(path: database.path, configuration: configuration)
        let parts = try queue.read { db in try presentSelf(in: db, persona: nil, document: nil) }
        try queue.close()
        return parts
    }

    public func selfLastChangedAt() async throws -> String? {
        try await dbPool.read { db in
            try String.fetchOne(db, sql: "SELECT MAX(MAX(arrived_at, COALESCE(left_at, arrived_at))) FROM self_in_mind")
        }
    }

    @discardableResult
    public func changeSelf(
        document: String,
        persona: String = SelfInMind.canonical,
        by author: SelfInMind.Author,
        origin: String? = nil,
        reason: String,
        leaving: [String] = [],
        _ change: @Sendable @escaping (_ current: String?) throws -> String?
    ) async throws -> SelfInMind.Change {
        try SelfInMind.requireHeld(persona: persona, document: document)
        let applied = try await dbPool.write { db in
            try Self.applySelf(
                in: db, document: document, persona: persona, by: author, origin: origin, reason: reason, leaving: leaving, change)
        }
        if applied.changed { await publishSelf(applied, reason: reason) }
        return applied
    }

    @discardableResult
    public func changeSelf(
        documents: [String],
        persona: String = SelfInMind.canonical,
        by author: SelfInMind.Author,
        origin: String? = nil,
        reason: String,
        _ change: @Sendable @escaping (_ document: String, _ current: String?) throws -> String?
    ) async throws -> [SelfInMind.Change] {
        for document in documents { try SelfInMind.requireHeld(persona: persona, document: document) }
        let applied = try await dbPool.write { db in
            try documents.map { document in
                try Self.applySelf(in: db, document: document, persona: persona, by: author, origin: origin, reason: reason) {
                    try change(document, $0)
                }
            }
        }
        for change in applied where change.changed { await publishSelf(change, reason: reason) }
        return applied
    }

    @discardableResult
    public func removeAllSelf(by author: SelfInMind.Author, reason: String) async throws -> [SelfInMind.Change] {
        let applied = try await dbPool.write { db in
            try Row.fetchAll(db, sql: "SELECT DISTINCT persona, document FROM self_in_mind WHERE left_at IS NULL ORDER BY persona, document")
                .map { row in
                    try Self.applySelf(
                        in: db, document: row["document"], persona: row["persona"], by: author, origin: nil, reason: reason) { _ in nil }
                }
        }
        for change in applied where change.changed { await publishSelf(change, reason: reason) }
        return applied
    }

    static func arriveEarlierForm(in db: Database, dataRoot: URL) throws {
        guard try db.tableExists("self_accounts") else { return }
        if try NativeAgentPublicSafety.checkedOnboardingCompletion(dataRoot: dataRoot) {
            for (persona, document, file) in try earlierFormDocuments(root: PersistenceCore.defaultPersonaRoot(dataRoot: dataRoot)) {
                try SelfInMind.requireHeld(persona: persona, document: document)
                let bytes = try Data(contentsOf: file)
                let mark = file.appendingPathExtension("printing")
                if try arrivalEntry(mark)?.kind == S_IFREG, try Data(contentsOf: mark) == Data(SHA256Hex.of(bytes).utf8) {
                    continue
                }
                let text = document == "USER" ? UserPicture.arrived(arrivedText(bytes)) : arrivedText(bytes)
                let mind = SelfInMind.text(try presentSelf(in: db, persona: persona, document: document))
                let printed = try String.fetchOne(
                    db, sql: "SELECT printed_digest FROM self_accounts WHERE persona = ? AND document = ?",
                    arguments: [persona, document])
                guard !SelfInMind.same(mind, text), printed != SHA256Hex.of(bytes) else { continue }
                _ = try applySelf(
                    in: db, document: document, persona: persona, by: .account,
                    origin: file.lastPathComponent, reason: mind == nil ? "arrived" : "edited on disk") { _ in text }
            }
        }
        try db.execute(sql: "DROP TABLE self_accounts")
    }

    static func arrivedText(_ bytes: Data) -> String {
        String(decoding: bytes, as: UTF8.self).filter { $0 != "\u{0}" }
    }

    static func arrivalEntry(_ url: URL, following: Bool = false) throws -> (kind: mode_t, modified: Date)? {
        var status = stat()
        guard unsafe (following ? stat(url.path, &status) : lstat(url.path, &status)) == 0 else {
            let code = errno
            guard code == ENOENT || code == ENOTDIR else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: url.path])
            }
            return nil
        }
        let modified = status.st_mtimespec
        return (status.st_mode & S_IFMT, Date(timeIntervalSince1970: Double(modified.tv_sec) + Double(modified.tv_nsec) / 1e9))
    }

    static func arrivalListing(_ directory: URL) throws -> [URL] {
        guard try arrivalEntry(directory, following: true)?.kind == S_IFDIR else { return [] }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { !$0.lastPathComponent.hasPrefix(".") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private static func earlierFormDocuments(root: URL) throws -> [(persona: String, document: String, file: URL)] {
        func held(in folder: URL, persona: String) throws -> [(persona: String, document: String, file: URL)] {
            try SelfInMind.documents.map { (persona: persona, document: $0, file: folder.appendingPathComponent($0 + ".md")) }
                .filter { try arrivalEntry($0.file)?.kind == S_IFREG }
        }
        var documents = try held(in: root, persona: SelfInMind.canonical)
        for entry in try arrivalListing(root) {
            guard try arrivalEntry(entry)?.kind == S_IFDIR else { continue }
            if entry.lastPathComponent == "surfaces" {
                for file in try arrivalListing(entry) where file.pathExtension == "md" {
                    guard try arrivalEntry(file)?.kind == S_IFREG else { continue }
                    documents.append((
                        persona: SelfInMind.canonical,
                        document: SelfInMind.surfaceDocument(file.deletingPathExtension().lastPathComponent), file: file))
                }
            } else if entry.lastPathComponent != SelfInMind.canonical {
                documents += try held(in: entry, persona: entry.lastPathComponent)
            }
        }
        return documents
    }

    private static func applySelf(
        in db: Database,
        document: String,
        persona: String,
        by author: SelfInMind.Author,
        origin: String?,
        reason: String,
        leaving: [String] = [],
        _ change: (String?) throws -> String?
    ) throws -> SelfInMind.Change {
        let now = NativeTimestampFormat.fractionalZulu(Date())
        let present = try presentSelf(in: db, persona: persona, document: document)
        guard Set(leaving).isSubset(of: present.map(\.id)) else { throw SelfInMind.PassageError.notHeld }
        let before = SelfInMind.text(present)
        let after = try change(before)
        if after?.contains("\u{0}") == true {
            throw MemoryV2Error.underlying("\(document) would hold a NUL character; nothing was changed.")
        }
        guard !SelfInMind.same(after, before) else {
            return SelfInMind.Change(persona: persona, document: document, before: before, after: before, arrived: [], left: [])
        }
        let reconciled = SelfInMind.reconcile(
            present: present, blocks: after.map { $0.isEmpty ? [""] : SelfInMind.blocks($0) } ?? [], leaving: Set(leaving))
        for left in reconciled.left {
            try db.execute(
                sql: "UPDATE self_in_mind SET left_at = ?, left_by = ?, left_reason = ? WHERE id = ?",
                arguments: [now, author.rawValue, reason, left.id])
        }
        for kept in reconciled.kept where kept.position != kept.part.position || !SelfInMind.same(kept.text, kept.part.text) {
            try db.execute(
                sql: "UPDATE self_in_mind SET position = ?, text = ? WHERE id = ?",
                arguments: [kept.position, kept.text, kept.part.id])
        }
        var arrived: [SelfInMind.Part] = []
        for block in reconciled.arrived {
            let part = SelfInMind.Part(
                id: UUID().uuidString, persona: persona, document: document, position: block.position, text: block.text,
                author: author, origin: origin, arrivedAt: now)
            try db.execute(
                sql: """
                    INSERT INTO self_in_mind (id, persona, document, position, text, author, origin, arrived_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [part.id, persona, document, part.position, part.text, author.rawValue, origin, now])
            arrived.append(part)
        }
        return SelfInMind.Change(
            persona: persona, document: document, before: before, after: after, arrived: arrived, left: reconciled.left)
    }

    static func presentSelf(in db: Database, persona: String?, document: String?) throws -> [SelfInMind.Part] {
        var sql = "SELECT id, persona, document, position, text, author, origin, arrived_at FROM self_in_mind WHERE left_at IS NULL"
        var arguments: [String] = []
        if let persona {
            sql += " AND persona = ?"
            arguments.append(persona)
        }
        if let document {
            sql += " AND document = ?"
            arguments.append(document)
        }
        sql += " ORDER BY persona, document, position"
        return try Row.fetchAll(db, sql: sql, arguments: StatementArguments(arguments)).map { row in
            let written: String = row["author"]
            guard let author = SelfInMind.Author(rawValue: written) else {
                throw MemoryV2Error.underlying("self_in_mind row \(row["id"] as String) names an unknown author: \(written)")
            }
            return SelfInMind.Part(
                id: row["id"], persona: row["persona"], document: row["document"], position: row["position"],
                text: row["text"], author: author, origin: row["origin"], arrivedAt: row["arrived_at"])
        }
    }

    private func publishSelf(_ change: SelfInMind.Change, reason: String) async {
        await DerivedStateInvalidationCenter.shared.publish(DerivedSourceChange(
            namespace: "persona",
            stableID: change.persona == SelfInMind.canonical ? change.document : change.persona + "/" + change.document,
            operation: .changed,
            canonicalLocator: path.path,
            reason: reason
        ))
        NotificationCenter.default.post(name: SelfInMind.changed, object: nil)
    }
}
