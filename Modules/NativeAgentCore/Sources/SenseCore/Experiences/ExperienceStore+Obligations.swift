import Foundation
import GRDB
import NativeAgentShared
// Blueprint: | `ExperienceStore+Obligations.swift` | Open obligations, which of some ids are on record at all, checked absence of claims, birth claim matches and unweighed happenings |

extension ExperienceStore {
    @concurrent nonisolated func unweighedHappenings() async throws -> [Experience] {
        try await reading {
            try Self.fold($0, matching: """
                experience.kind = ?
                  AND (json_extract(experience.born, '$.happening.kind') IN (?, ?)
                       OR json_extract(experience.born, '$.happening.settled') = 1)
                  AND NOT EXISTS (SELECT 1 FROM detail
                                  WHERE detail.source = ? AND detail.subject = experience.id AND detail.kind = ?)
                """, arguments: [Experience.Kind.happening.rawValue,
                                 Happening.Kind.world.rawValue, Happening.Kind.`self`.rawValue,
                                 Attention.detailSource, Attention.weighKind], order: "experience.at, experience.rowid")
        }
    }

    public nonisolated func open() async throws -> [Experience] {
        let made = try await circulation()
        if made.unreadable.isEmpty { return made.open }
        return try await reading { try Self.fold($0, matching: "experience.open", order: "experience.at, experience.rowid") }
    }

    public nonisolated func openIDs() async throws -> Set<String> {
        try await reading { db in Set(try String.fetchAll(db, sql: "SELECT id FROM experience WHERE open")) }
    }

    public nonisolated func recorded(_ ids: [String]) async throws -> Set<String> {
        guard !ids.isEmpty else { return [] }
        let asked = String(decoding: try JSONEncoder().encode(ids), as: UTF8.self)
        return try await reading { db in
            Set(try String.fetchAll(db, sql: "SELECT id FROM experience WHERE id IN (SELECT value FROM json_each(?))", arguments: [asked]))
        }
    }

    public func open(addressedTo who: String) throws -> [Experience] {
        let address = Experience.addressSpellings(who), pool = try database()
        if let kept = heldCirculation(), kept.unreadable.isEmpty {
            return kept.open.filter { $0.addressedTo.contains(address.current) || $0.addressedTo.contains(address.earlier) }
        }
        return try pool.read {
            try Self.fold($0, matching: """
                experience.open AND experience.id IN (SELECT experience_id FROM experience_address WHERE address IN (?, ?) OR address IS NULL)
                """, arguments: [address.current, address.earlier], order: "experience.at, experience.rowid")
        }
    }

    @concurrent public nonisolated func open(kind: Experience.Kind) async throws -> [Experience] {
        if let kept = heldCirculation(), kept.unreadable.isEmpty { return kept.open.filter { $0.kind == kind } }
        return try await reading {
            try Self.fold($0, matching: "experience.open AND experience.kind = ?", arguments: [kind.rawValue], order: "experience.at, experience.rowid")
        }
    }

    func open(claiming lines: [String], idPrefix: String? = nil) throws -> [Experience] {
        guard !lines.isEmpty else { return [] }
        let pool = try database()
        if let current = heldCirculation(), current.unreadable.isEmpty,
           !current.open.contains(where: { row in row.claims.contains { lines.contains($0.claim) } }) {
            return []
        }
        return try pool.read { try Self.open(claiming: lines, idPrefix: idPrefix, in: $0) }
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
