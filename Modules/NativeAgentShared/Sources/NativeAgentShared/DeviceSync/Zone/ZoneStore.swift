import Foundation
// Blueprint: | `ZoneStore.swift` | The conversation as one device holds it: every thing, and the place it was read to, saved together, so two processes can never both write a place |

public final class ZoneStore: Sendable {
    let database: ZoneDatabase
    public let url: URL

    public func connection() throws -> ZoneStore { try ZoneStore(prepared: self) }

    private init(prepared store: ZoneStore) throws {
        url = store.url
        database = try ZoneDatabase(url, prepared: true, protectWrite: store.database.protectWrite)
    }

    #if os(iOS)
    public init(borrowing url: URL) throws {
        self.url = url
        database = try ZoneDatabase(url, prepared: true, borrowing: true)
    }

    public func close() { database.close() }
    #endif

    public init(_ url: URL, protectWrite: (@Sendable () throws -> @Sendable () -> Void)? = nil) throws {
        self.url = url
        database = try ZoneDatabase(url, protectWrite: protectWrite)
        try database.write { run in
            _ = try run("""
                CREATE TABLE IF NOT EXISTS thing(name TEXT PRIMARY KEY, kind TEXT NOT NULL, pen TEXT NOT NULL, session TEXT,
                body TEXT NOT NULL, at REAL NOT NULL, seal TEXT NOT NULL, system BLOB, saved REAL,
                ordinal REAL, words TEXT, laying INTEGER NOT NULL, handled INTEGER NOT NULL DEFAULT 0, digest TEXT)
                """, [])
            if try run("SELECT 1 FROM pragma_table_info('thing') WHERE name = 'digest'", []).isEmpty {
                _ = try run("ALTER TABLE thing ADD COLUMN digest TEXT", [])
            }
            if try run("SELECT 1 FROM pragma_table_info('thing') WHERE name = 'filenames'", []).isEmpty {
                _ = try run("ALTER TABLE thing ADD COLUMN filenames TEXT", [])
            }
            #if os(iOS)
            _ = try run("CREATE INDEX IF NOT EXISTS thing_date ON thing(kind, at, name)", [])
            #endif
            _ = try run("CREATE INDEX IF NOT EXISTS thing_order ON thing(kind, session, ordinal)", [])
            _ = try run("CREATE TABLE IF NOT EXISTS fact(key TEXT PRIMARY KEY, value) WITHOUT ROWID", [])
            _ = try run("CREATE TABLE IF NOT EXISTS drawn(message TEXT PRIMARY KEY, at REAL NOT NULL) WITHOUT ROWID", [])
            if try run("SELECT 1 FROM pragma_table_info('drawn') WHERE name = 'session'", []).isEmpty {
                _ = try run("ALTER TABLE drawn ADD COLUMN session TEXT", [])
                _ = try run("ALTER TABLE drawn ADD COLUMN ended INTEGER", [])
            }
            _ = try run("CREATE TABLE IF NOT EXISTS laid(name TEXT PRIMARY KEY, session TEXT, digest TEXT NOT NULL, ordinal REAL, extra TEXT, drawn TEXT) WITHOUT ROWID", [])
            #if os(macOS)
            _ = try run("CREATE INDEX IF NOT EXISTS laid_order ON laid(session, ordinal)", [])
            #endif
            if try !run("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'owed'", []).isEmpty {
                if try !run("SELECT 1 FROM owed LIMIT 1", []).isEmpty {
                    _ = try run("DELETE FROM fact WHERE key IN ('place', 'whole')", [])
                }
                _ = try run("DROP TABLE owed", [])
            }
            if try run("SELECT 1 FROM pragma_table_info('laid') WHERE name = 'drawn'", []).isEmpty {
                _ = try run("ALTER TABLE laid ADD COLUMN drawn TEXT", [])
            }
        }
    }

    public static func isDamaged(_ error: any Error) -> Bool {
        guard let failure = error as? ZoneDatabase.Failure else { return false }
        return [11, 26].contains(failure.code & 0xff)
    }

    public var place: Data? {
        get throws { try fact("place").flatMap(\.data) }
    }

    public var isWhole: Bool {
        get throws { try fact("whole").flatMap(\.int) == 1 }
    }

    public var isReadingAnew: Bool {
        get throws { try fact("sweeps").flatMap(\.int) == 1 }
    }

    func fact(_ key: String) throws -> ZoneDatabase.Value? {
        try database.read("SELECT value FROM fact WHERE key = ?", [.text(key)]).first?.first
    }

    public func note(_ key: String) throws -> String? { try fact("note." + key)?.text }

    public func notes(_ prefix: String) throws -> [(key: String, value: String)] {
        try database.read("SELECT key, value FROM fact WHERE key LIKE ? ORDER BY key", [.text("note." + prefix + "%")]).compactMap { row in
            guard let key = row[0].text, let value = row[1].text else { return nil }
            return (String(key.dropFirst(5)), value)
        }
    }

    public func setNote(_ key: String, _ value: String?) throws {
        try setNotes(CollectionOfOne((key, value)))
    }

    public func setNotes(_ notes: some Sequence<(String, String?)>) throws {
        try database.write { run in
            for (key, value) in notes {
                if let value { _ = try run("INSERT OR REPLACE INTO fact(key, value) VALUES(?, ?)", [.text("note." + key), .text(value)]) }
                else { _ = try run("DELETE FROM fact WHERE key = ?", [.text("note." + key)]) }
            }
        }
    }

    public func layAgain() throws {
        try database.write { run in
            _ = try run("DELETE FROM thing WHERE NOT (kind = ? AND pen = ? AND handled = 0)",
                        [.text(ZoneThing.Kind.letter.rawValue), .text(ZoneThing.Pen.user.rawValue)])
            _ = try run("DELETE FROM fact WHERE key IN ('place', 'whole', 'sweeps', 'laying') OR key LIKE 'note.laid.%'", [])
            _ = try run("DELETE FROM laid WHERE name LIKE 'f.%'", [])
            _ = try run("UPDATE laid SET digest = ?", [.text(Laid.owed)])
        }
    }

    public func forgetPlace(_ expired: Data) throws {
        try database.write { run in
            guard try run("SELECT value FROM fact WHERE key = 'place'", []).first?.first?.data == expired else { return }
            _ = try run("DELETE FROM fact WHERE key IN ('place', 'whole')", [])
        }
    }

    @discardableResult
    public func keep(_ page: ZoneRead, from start: Data?) throws -> Bool {
        if let start, page.place == start, !page.more, page.changed.isEmpty, page.deleted.isEmpty,
           try !database.read("""
               SELECT 1 FROM fact WHERE key = 'place' AND value = ?
               AND EXISTS (SELECT 1 FROM fact WHERE key = 'whole' AND value = 1)
               AND NOT EXISTS (SELECT 1 FROM fact WHERE key = 'sweeps' AND value = 1)
               """, [.data(start)]).isEmpty { return true }
        return try database.write { run in
            let held = try run("SELECT value FROM fact WHERE key = 'place'", []).first?.first?.data
            guard held == start else { return false }
            var laying = try run("SELECT value FROM fact WHERE key = 'laying'", []).first?.first?.int ?? 0
            if page.place != nil, start == nil {
                laying += 1
                _ = try run("INSERT OR REPLACE INTO fact(key, value) VALUES('laying', ?)", [.int(laying)])
                _ = try run("INSERT OR REPLACE INTO fact(key, value) VALUES('sweeps', 1)", [])
            }
            for thing in page.changed { try Self.put(thing, laying: laying, run) }
            for name in page.deleted { _ = try run("DELETE FROM thing WHERE name = ?", [.text(name)]) }
            guard let place = page.place else { return true }
            _ = try run("INSERT OR REPLACE INTO fact(key, value) VALUES('place', ?)", [.data(place)])
            _ = try run("INSERT OR REPLACE INTO fact(key, value) VALUES('whole', ?)", [.int(page.more ? 0 : 1)])
            if !page.more {
                if try run("SELECT value FROM fact WHERE key = 'sweeps'", []).first?.first?.int == 1 {
                    _ = try run("DELETE FROM thing WHERE laying < ?", [.int(laying)])
                    _ = try run("DELETE FROM fact WHERE key = 'sweeps'", [])
                }
            }
            return true
        }
    }

    public func put(_ things: [ZoneThing]) throws {
        try database.write { run in
            let laying = try run("SELECT value FROM fact WHERE key = 'laying'", []).first?.first?.int ?? 0
            for thing in things { try Self.put(thing, laying: laying, run) }
        }
    }

    public func remove(_ names: [String]) throws {
        try database.write { run in
            for name in names { _ = try run("DELETE FROM thing WHERE name = ?", [.text(name)]) }
        }
    }

    private static func put(_ thing: ZoneThing, laying: Int64,
                            _ run: (String, [ZoneDatabase.Value]) throws -> [[ZoneDatabase.Value]]) throws {
        var ordinal: Double?
        if thing.kind == .message {
            guard let order = try? thing.read(ZoneMessage.Ordering.self) else { return }
            ordinal = order.ordinal
        }
        _ = try run("""
            INSERT INTO thing(name, kind, pen, session, body, at, seal, system, saved, ordinal, laying, digest)
            VALUES(?,?,?,?,?,?,?,?,?,?,?,?)
            ON CONFLICT(name) DO UPDATE SET kind=excluded.kind, pen=excluded.pen, session=excluded.session, body=CASE WHEN thing.handled = 1 THEN thing.body ELSE excluded.body END,
            at=excluded.at, seal=excluded.seal, system=excluded.system, saved=excluded.saved, ordinal=excluded.ordinal,
            words=NULL, filenames=NULL, laying=excluded.laying, digest=excluded.digest
            """, [.text(thing.name), .text(thing.kind.rawValue), .text(thing.pen.rawValue), .init(thing.session), .text(thing.body),
                  .real(thing.at.timeIntervalSince1970), .text(thing.seal), .init(thing.saved?.system),
                  .init(thing.saved?.at?.timeIntervalSince1970), .init(ordinal), .int(laying), .init(thing.sealedBody)])
    }

    static let columns = "name, kind, pen, session, body, at, seal, system, saved, digest"

    static func thing(_ row: [ZoneDatabase.Value]) -> ZoneThing? {
        guard row.count >= 10, let name = row[0].text, let kind = row[1].text.flatMap(ZoneThing.Kind.init(rawValue:)),
              let pen = row[2].text.flatMap(ZoneThing.Pen.init(rawValue:)) else { return nil }
        var thing = ZoneThing(name: name, kind: kind, pen: pen, session: row[3].text, body: row[4].text ?? "",
                         at: Date(timeIntervalSince1970: row[5].real ?? 0), seal: row[6].text ?? "",
                         saved: row[7].data.map { ZoneSaved(system: $0, at: row[8].real.map(Date.init(timeIntervalSince1970:))) })
        thing.sealedBody = row[9].text
        return thing
    }

    static let displayColumns = "name, kind, pen, session, body, at, seal, NULL, NULL, digest"

    public func displayThing(_ name: String) throws -> ZoneThing? {
        try database.read("SELECT \(Self.displayColumns) FROM thing WHERE name = ?", [.text(name)]).first.flatMap(Self.thing)
    }

    public func thing(_ name: String) throws -> ZoneThing? {
        try database.read("SELECT \(Self.columns) FROM thing WHERE name = ?", [.text(name)]).first.flatMap(Self.thing)
    }

    @concurrent
    public func latestMacContact(after date: Date, secret: Data) async throws -> Date? {
        var skipped: Int64 = 0
        while let row = try database.read("""
            SELECT \(Self.columns) FROM thing WHERE rowid = (
                SELECT rowid FROM thing WHERE pen = ? AND saved > ? AND handled = 0
                ORDER BY saved DESC, rowid DESC LIMIT 1 OFFSET ?)
            """, [.text(ZoneThing.Pen.agent.rawValue), .real(date.timeIntervalSince1970), .int(skipped)]).first {
            if let thing = Self.thing(row), let at = thing.saved?.at, thing.isSealed(with: secret) { return at }
            skipped += 1
        }
        return nil
    }

    public func things(_ kind: ZoneThing.Kind, pen: ZoneThing.Pen? = nil, forDisplay: Bool = false) throws -> [ZoneThing] {
        try database.read("SELECT \(forDisplay ? Self.displayColumns : Self.columns) FROM thing WHERE kind = ?" + (pen == nil ? "" : " AND pen = ?") + " ORDER BY at",
                          [.text(kind.rawValue)] + (pen.map { [.text($0.rawValue)] } ?? [])).compactMap(Self.thing)
    }

    public func deviceNames() throws -> Set<String> {
        let rows = try database.read("SELECT name FROM thing WHERE kind = ? AND pen IN (?, ?)",
                                     [.text(ZoneThing.Kind.device.rawValue), .text(ZoneThing.Pen.user.rawValue), .text(ZoneThing.Pen.agent.rawValue)])
        return Set(rows.compactMap { $0[0].text })
    }

    public func letters(pen: ZoneThing.Pen) throws -> [ZoneThing] {
        try database.read("SELECT \(Self.columns) FROM thing WHERE kind = ? AND pen = ? AND handled = 0 ORDER BY at",
                          [.text(ZoneThing.Kind.letter.rawValue), .text(pen.rawValue)]).compactMap(Self.thing)
    }

    public func handled(letter name: String, stays: Bool = false) throws {
        try database.write { run in
            _ = try run("UPDATE thing SET handled = 1, body = ? || CASE WHEN body LIKE '%\"whole\":%' THEN ' file' ELSE '' END WHERE name = ?",
                        [.text(stays ? "stays" : ""), .text(name)])
        }
    }

    public func takenRequests() throws -> [String] {
        try database.read("SELECT name FROM thing WHERE kind = ? AND pen = ? AND handled = 1 AND body LIKE 'stays%' ORDER BY name",
                          [.text(ZoneThing.Kind.letter.rawValue), .text(ZoneThing.Pen.agent.rawValue)]).compactMap { $0.first?.text }
    }

    public func handledLetters(pen: ZoneThing.Pen, stayedSince date: Date) throws -> [String] {
        try database.read("SELECT name, body FROM thing WHERE kind = ? AND pen = ? AND handled = 1 AND (body NOT LIKE 'stays%' OR at < ?)",
                          [.text(ZoneThing.Kind.letter.rawValue), .text(pen.rawValue), .real(date.timeIntervalSince1970)]).flatMap { row -> [String] in
            guard let name = row[0].text else { return [] }
            return row[1].text?.hasSuffix(" file") == true ? [name, ZoneName.file(0, of: name)] : [name]
        }
    }

    public struct MessageStamp: Sendable, Equatable {
        let name: String
        let session: String?
        let seal: String
        let at: Date
        let pen: ZoneThing.Pen

        public init(_ thing: ZoneThing) {
            name = thing.name
            session = thing.session
            seal = thing.seal
            at = thing.at
            pen = thing.pen
        }
    }

    public typealias MessageRow = (name: String, changed: ZoneThing?)

    public func messages(in session: String, at ordinal: Double = .greatestFiniteMagnitude, before: Bool = true,
                         count: Int, known: [MessageStamp]) throws -> [MessageRow] {
        let order = before ? "DESC" : "ASC"
        let stamps = known.filter { $0.session == session }
        let slots = Array(repeating: "(?,?,?,?)", count: stamps.count).joined(separator: ",")
        let hit = stamps.isEmpty ? "0" : "(name, seal, at, pen) IN (VALUES \(slots))"
        var values: [ZoneDatabase.Value] = [.text(ZoneThing.Kind.message.rawValue), .text(session), .real(ordinal),
                                            .int(Int64(count + 1)), .int(Int64(count))]
        for stamp in stamps {
            values += [.text(stamp.name), .text(stamp.seal), .real(stamp.at.timeIntervalSince1970), .text(stamp.pen.rawValue)]
        }
        let rows = try database.read("""
            WITH page AS (
                SELECT rowid AS id, row_number() OVER (ORDER BY ordinal \(order), rowid \(order)) AS n
                FROM thing WHERE kind = ? AND session = ? AND ordinal \(before ? "<" : ">=") ?
                ORDER BY ordinal \(order), rowid \(order) LIMIT ?
            )
            SELECT name, kind, pen, session, CASE WHEN n > ? OR \(hit) THEN NULL ELSE body END,
                   at, seal, NULL, NULL, digest
            FROM page CROSS JOIN thing WHERE thing.rowid = page.id ORDER BY n
            """, values)
        var messages = try rows.map { row -> MessageRow in
            guard let name = row[0].text else { throw CocoaError(.fileReadCorruptFile) }
            if row[4] == .null { return (name, nil) }
            guard let thing = Self.thing(row) else { throw CocoaError(.fileReadCorruptFile) }
            return (name, thing)
        }
        if before { messages.reverse() }
        return messages
    }

    public func firstMessage<Value>(in session: String, from start: Double, before end: Double, newestFirst: Bool,
                                    pageSize: Int, matching match: (ZoneThing) throws -> Value?) throws -> Value? {
        let order = newestFirst ? "DESC" : "ASC"
        let past = newestFirst ? "<" : ">"
        var place = newestFirst ? end : start
        var name = ""
        while true {
            try Task.checkCancellation()
            let rows = try database.read("""
                SELECT \(Self.displayColumns), ordinal FROM thing WHERE kind = ? AND session = ? AND pen = ?
                AND ordinal >= ? AND ordinal < ? AND (ordinal, name) \(past) (?, ?)
                ORDER BY ordinal \(order), name \(order) LIMIT ?
                """, [.text(ZoneThing.Kind.message.rawValue), .text(session), .text(ZoneThing.Pen.agent.rawValue),
                      .real(start), .real(end), .real(place), .text(name), .int(Int64(pageSize))])
            for row in rows {
                if let thing = Self.thing(row), let value = try match(thing) { return value }
            }
            guard rows.count == pageSize, let last = rows.last, let ordinal = last.last?.real, let key = last.first?.text else { return nil }
            (place, name) = (ordinal, key)
        }
    }

    public func ordinal(of name: String, in session: String) throws -> Double? {
        try database.read("SELECT ordinal FROM thing WHERE name = ? AND session = ? AND kind = ?",
                          [.text(name), .text(session), .text(ZoneThing.Kind.message.rawValue)]).first?.first?.real
    }

    public func pressed(last count: Int) throws -> [ZoneThing] {
        try database.read("""
            SELECT \(Self.displayColumns) FROM thing WHERE kind = ? AND body LIKE '%"pressed":%' ORDER BY at DESC LIMIT ?
            """, [.text(ZoneThing.Kind.message.rawValue), .int(Int64(count))]).compactMap(Self.thing)
    }

    public func drew(_ messages: Set<String>, ended: Set<String>, in session: String, bookmark: String?, at: Date) throws {
        try database.write { run in
            for message in messages {
                _ = try run("""
                    INSERT INTO drawn(message, at, session, ended) VALUES(?, ?, ?, ?)
                    ON CONFLICT(message) DO UPDATE SET session = excluded.session, ended = 1, at = excluded.at
                    WHERE excluded.ended = 1 AND drawn.ended IS NOT 1
                    """, [.text(message), .real(at.timeIntervalSince1970), .text(session), .int(ended.contains(message) ? 1 : 0)])
            }
            if let bookmark {
                _ = try run("INSERT OR REPLACE INTO fact(key, value) VALUES(?, ?)", [.text("note.read." + session), .text(bookmark)])
            }
            _ = try run("DELETE FROM drawn WHERE at < (SELECT at FROM drawn ORDER BY at DESC LIMIT 1 OFFSET 39)", [])
        }
    }

    public func forgetRead(in session: String) throws {
        try database.write { run in _ = try run("DELETE FROM fact WHERE key = ?", [.text("note.read." + session)]) }
    }

    public func drawn() throws -> [ZoneDevice.Drawn] {
        try database.read("SELECT message, at, session, ended FROM drawn ORDER BY at DESC").compactMap { row in
            guard let message = row[0].text, let at = row[1].real else { return nil }
            return .init(message: message, at: Date(timeIntervalSince1970: at), session: row[2].text, ended: row[3].int.map { $0 == 1 })
        }
    }
}
