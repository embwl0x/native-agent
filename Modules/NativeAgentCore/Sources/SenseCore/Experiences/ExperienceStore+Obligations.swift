import GRDB
import NativeAgentShared
// Blueprint: | `ExperienceStore+Obligations.swift` | Open obligations, repair work and unweighed happenings |

extension ExperienceStore {
    /// Pending input is retained by its committed weighing, never by its age or position in a page.
    func unweighedHappenings() throws -> [Experience] {
        try database().read {
            try Self.fold($0, matching: """
                experience.id IN (
                    SELECT pending.id FROM experience AS pending
                    WHERE pending.kind = ?
                      AND json_extract(pending.born, '$.happening.kind') IN (?, ?)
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

    /// Open records addressed to one reader, selected before folding: a damaged record addressed elsewhere never closes this reader's view.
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

    /// Open records whose birth claims one of these lines, selected before folding, for the same reason: a repair debt or a flow
    /// reads the records it names.
    func open(claiming lines: [String]) throws -> [Experience] {
        guard !lines.isEmpty else { return [] }
        if let circulation = try warmCirculation(), circulation.unreadable.isEmpty {
            if lines.count == 1 { return circulation.openByBornClaim[lines[0]] ?? [] }
            var matchedSlices: [[Experience]] = []
            for line in lines {
                if let slice = circulation.openByBornClaim[line], !slice.isEmpty { matchedSlices.append(slice) }
            }
            if matchedSlices.isEmpty { return [] }
            if matchedSlices.count == 1 { return matchedSlices[0] }
            var ids: Set<String> = []
            for slice in matchedSlices {
                for experience in slice { ids.insert(experience.id) }
            }
            return circulation.open.filter { ids.contains($0.id) }
        }
        return try database().read { try Self.open(claiming: lines, in: $0) }
    }

    static func open(claiming lines: [String], in db: Database) throws -> [Experience] {
        try fold(db, matching: """
            experience.open AND experience.id IN (
                SELECT experience.id FROM experience,
                    json_each(CASE WHEN json_valid(experience.born) THEN experience.born ELSE '{}' END, '$.claims') AS line
                WHERE experience.open AND CASE WHEN line.type = 'object' THEN json_extract(line.value, '$.claim') END
                    IN (\(lines.map { _ in "?" }.joined(separator: ", "))))
            """, arguments: StatementArguments(lines), order: "experience.at, experience.rowid")
    }

    /// An exact repair retry needs the debt for its operation, independent of other open records.
    func openRepair(operation: String) throws -> [Experience] {
        if let circulation = try warmCirculation(), circulation.unreadable.isEmpty {
            return circulation.openByBornDomain[operation] ?? []
        }
        return try database().read {
            try Self.fold($0, matching: """
                experience.open AND CASE WHEN json_valid(experience.born)
                    THEN json_extract(experience.born, '$.outcome.domain') END = ?
                """, arguments: [operation])
        }
    }
}
