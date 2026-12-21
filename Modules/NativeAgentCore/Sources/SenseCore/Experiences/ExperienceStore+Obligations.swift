import Foundation
import GRDB
import NativeAgentShared
// Blueprint: | `ExperienceStore+Obligations.swift` | Open obligations, checked absence of claims, birth claim matches and unweighed happenings |

extension ExperienceStore {
    func unweighedHappenings() throws -> [Experience] {
        try database().read {
            try Self.fold($0, matching: """
                experience.id IN (
                    SELECT pending.id FROM experience AS pending
                    WHERE pending.kind = ?
                      AND (json_extract(pending.born, '$.happening.kind') IN (?, ?)
                           OR json_extract(pending.born, '$.happening.settled') = 1)
                      AND NOT EXISTS (SELECT 1 FROM detail
                                      WHERE detail.source = ? AND detail.subject = pending.id AND detail.kind = ?)
                    ORDER BY pending.at, pending.rowid)
                """, arguments: [Experience.Kind.happening.rawValue,
                                 Happening.Kind.world.rawValue, Happening.Kind.`self`.rawValue,
                                 Attention.detailSource, Attention.weighKind], order: "experience.at, experience.rowid")
        }
    }

    public func open() throws -> [Experience] {
        let circulation = try loadCirculation()
        if circulation.unreadable.isEmpty { return circulation.open }
        return try database().read { try Self.fold($0, matching: "experience.open", order: "experience.at, experience.rowid") }
    }

    public func openIDs() throws -> Set<String> {
        return try database().read { db in Set(try String.fetchAll(db, sql: "SELECT id FROM experience WHERE open")) }
    }

    public func open(addressedTo who: String) throws -> [Experience] {
        let address = Experience.addressSpellings(who)
        if let circulation = try warmCirculation(), circulation.unreadable.isEmpty {
            return circulation.open.filter { $0.addressedTo.contains(address.current) || $0.addressedTo.contains(address.earlier) }
        }
        return try database().read {
            try Self.fold($0, matching: """
                experience.open AND experience.id IN (SELECT experience_id FROM experience_address WHERE address IN (?, ?) OR address IS NULL)
                """, arguments: [address.current, address.earlier], order: "experience.at, experience.rowid")
        }
    }

    public func open(kind: Experience.Kind) throws -> [Experience] {
        if let circulation = try warmCirculation(), circulation.unreadable.isEmpty {
            return circulation.openByKind[kind] ?? []
        }
        return try database().read {
            try Self.fold($0, matching: "experience.open AND experience.kind = ?", arguments: [kind.rawValue], order: "experience.at, experience.rowid")
        }
    }

    func open(claiming lines: [String], idPrefix: String? = nil) throws -> [Experience] {
        guard !lines.isEmpty else { return [] }
        if let current = try warmCirculation(), current.unreadable.isEmpty,
           !current.open.contains(where: { row in row.claims.contains { lines.contains($0.claim) } }) {
            return []
        }
        return try database().read { try Self.open(claiming: lines, idPrefix: idPrefix, in: $0) }
    }

    private struct BirthClaims: Decodable {
        struct Line: Decodable { let claim: String }
        let claims: [Line]
    }

    static func open(claiming lines: [String], idPrefix: String? = nil, in db: Database) throws -> [Experience] {
        guard !lines.isEmpty else { return [] }
        let requested = Set(lines)
        let rows = try Row.fetchCursor(db, sql: "SELECT id, born FROM experience WHERE open ORDER BY at, rowid")
        var ids: [String] = []
        while let row = try rows.next() {
            let id: String = row["id"]
            if let idPrefix, !id.hasPrefix(idPrefix) { continue }
            let born: String = row["born"]
            let birth: BirthClaims
            do { birth = try decoder.decode(BirthClaims.self, from: Data(born.utf8)) }
            catch { throw UnreadableBirth(id: id, detail: decodeFailure(error)) }
            if birth.claims.contains(where: { requested.contains($0.claim) }) { ids.append(id) }
        }
        guard !ids.isEmpty else { return [] }
        let selected = String(decoding: try JSONEncoder().encode(ids), as: UTF8.self)
        return try fold(db, matching: "experience.id IN (SELECT value FROM json_each(?))",
                        arguments: [selected], order: "experience.at, experience.rowid")
    }
}
