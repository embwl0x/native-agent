import Foundation
// Blueprint: | `ZoneStore+Laid.swift` | What the Mac last wrote for each thing and what it knows beside the saved row, so only what differs is written again; a finished save acknowledges what it sent and leaves what was noted meanwhile, and each row keeps what it was drawn from, so it is drawn again only when that differs, and what differs finds its conversations |

extension ZoneStore {
    public struct Laid: Sendable, Equatable {
        public static let growing = "growing"
        public static let owed = ""

        public let name: String
        public var digest: String
        public var ordinal: Double?
        public var extra: ZoneMessage?

        public init(name: String, digest: String, ordinal: Double? = nil, extra: ZoneMessage? = nil) {
            self.name = name
            self.digest = digest
            self.ordinal = ordinal
            self.extra = extra
        }
    }

    private static func laid(_ row: [ZoneDatabase.Value]) -> Laid? {
        guard let name = row[0].text, let digest = row[1].text else { return nil }
        return Laid(name: name, digest: digest, ordinal: row[2].real,
                    extra: row[3].text.flatMap { try? ZoneThing.read(ZoneMessage.self, $0) })
    }

    public func laid(in session: String?) throws -> [String: Laid] {
        let rows = if let session {
            try database.read("SELECT name, digest, ordinal, extra FROM laid WHERE session = ?", [.text(session)])
        } else {
            try database.read("SELECT name, digest, ordinal, extra FROM laid WHERE session IS NULL")
        }
        return Dictionary(uniqueKeysWithValues: rows.compactMap { Self.laid($0).map { ($0.name, $0) } })
    }

    public func laid(_ name: String) throws -> (session: String?, laid: Laid)? {
        guard let row = try database.read("SELECT name, digest, ordinal, extra, session FROM laid WHERE name = ?", [.text(name)]).first,
              let laid = Self.laid(row) else { return nil }
        return (row[4].text, laid)
    }

    public func laid(message id: String) throws -> (session: String?, laid: Laid)? {
        guard UUID(uuidString: id) != nil,
              let row = try database.read("SELECT name, digest, ordinal, extra, session FROM laid WHERE name LIKE ? LIMIT 1",
                                          [.text("m.%." + id.uppercased())]).first, let laid = Self.laid(row)
        else { return nil }
        return (row[4].text, laid)
    }

    public func laidSessions() throws -> [String] {
        try database.read("SELECT DISTINCT session FROM laid WHERE session IS NOT NULL").compactMap { $0[0].text }
    }

    public func unfinishedSessions() throws -> [(session: String, owed: Bool)] {
        try database.read("""
            SELECT session, MAX(digest = ?) FROM laid WHERE session IS NOT NULL AND digest IN (?, ?) GROUP BY session
            """, [.text(Laid.owed), .text(Laid.owed), .text(Laid.growing)]).compactMap { row in
                guard let session = row[0].text else { return nil }
                return (session, row[1].int == 1)
            }
    }

    public func laidMarks(for sessions: [String]) throws -> [String?] {
        var marks = [String?](repeating: nil, count: sessions.count)
        var rest = sessions[...]
        while !rest.isEmpty {
            let batch = rest.prefix(500)
            let slots = batch.indices.map { "(\($0), ?)" }.joined(separator: ",")
            let rows = try database.read("""
                WITH wanted(position, key) AS (VALUES \(slots))
                SELECT position, value FROM wanted JOIN fact USING(key)
                """, batch.map { .text("note.laid." + $0) })
            for row in rows {
                if let position = row[0].int { marks[Int(position)] = row[1].text }
            }
            rest = rest.dropFirst(batch.count)
        }
        return marks
    }

    public func drawn(in session: String) throws -> [String: String] {
        Dictionary(uniqueKeysWithValues: try database.read("SELECT name, drawn FROM laid WHERE session = ? AND drawn IS NOT NULL", [.text(session)])
            .compactMap { row -> (String, String)? in
                guard let name = row[0].text, let from = row[1].text else { return nil }
                return (name, from)
            })
    }

    public func noteDrawn(_ drawn: [(name: String, from: String?)]) throws {
        try database.write { run in
            for (name, from) in drawn { _ = try run("UPDATE laid SET drawn = ? WHERE name = ?", [.init(from), .text(name)]) }
        }
    }

    public func drawn(naming words: String) throws -> [(session: String, from: String)] {
        try database.read("SELECT session, drawn FROM laid WHERE session IS NOT NULL AND instr(drawn, ?) > 0", [.text(words)]).compactMap { row in
            guard let session = row[0].text, let from = row[1].text else { return nil }
            return (session, from)
        }
    }

    public func lastPlace(in session: String) throws -> Double {
        try database.read("SELECT MAX(ordinal) FROM laid WHERE session = ?", [.text(session)]).first?.first?.real ?? 0
    }

    public func newest(in session: String, last count: Int) throws -> [String] {
        try database.read("""
            SELECT name FROM laid WHERE session = ? AND name LIKE 'm.%' AND digest NOT IN (?, ?) ORDER BY ordinal DESC LIMIT ?
            """, [.text(session), .text(Laid.growing), .text(Laid.owed), .int(Int64(count))]).compactMap { $0[0].text }
    }

    public func noteLaid(_ things: [Laid], removed names: [String] = [], in session: String?) throws {
        let texts = try things.map { try $0.extra.map(ZoneThing.text) }
        try database.write { run in
            for (thing, extra) in zip(things, texts) {
                _ = try run("INSERT OR REPLACE INTO laid(name, session, digest, ordinal, extra) VALUES(?, ?, ?, ?, ?)",
                            [.text(thing.name), .init(session), .text(thing.digest), .init(thing.ordinal), .init(extra)])
            }
            for name in names { _ = try run("DELETE FROM laid WHERE name = ?", [.text(name)]) }
        }
    }

    public func noteSaved(_ things: [Laid], over read: [String: Laid], removed names: [String] = [], in session: String?) throws {
        let texts = try things.map { try $0.extra.map(ZoneThing.text) }
        try database.write { run in
            for (thing, extra) in zip(things, texts) {
                let now = try run("SELECT name, digest, ordinal, extra FROM laid WHERE name = ?", [.text(thing.name)]).first.flatMap { Self.laid($0) }
                guard now == read[thing.name] else {
                    _ = try run("UPDATE laid SET ordinal = ? WHERE name = ?", [.init(thing.ordinal), .text(thing.name)])
                    continue
                }
                _ = try run("INSERT OR REPLACE INTO laid(name, session, digest, ordinal, extra) VALUES(?, ?, ?, ?, ?)",
                            [.text(thing.name), .init(session), .text(thing.digest), .init(thing.ordinal), .init(extra)])
            }
            for name in names { _ = try run("DELETE FROM laid WHERE name = ?", [.text(name)]) }
        }
    }
}
