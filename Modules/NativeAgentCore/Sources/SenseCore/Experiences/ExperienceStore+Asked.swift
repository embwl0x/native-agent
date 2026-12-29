import Foundation
import GRDB
import NativeAgentShared
import PersistenceCore
// Blueprint: | `ExperienceStore+Asked.swift` | A question put to the record: which rows, grouped by one facet, and the tally that answers it (how many, first, last) counted where the rows are kept |

extension ExperienceStore {
    public enum Facet: String, Sendable, CaseIterable {
        case kind, status, day, source, subject, conversation, action, did, purpose, model

        public static let shared: [Facet] = [.kind, .status, .day]
        public static let ofExperiences: [Facet] = shared + [.action, .source, .subject]

        public var onlyKind: String? {
            switch self {
            case .action, .did: "tool.dispatch"
            case .purpose, .model: "llm.call"
            case .kind, .status, .day, .source, .subject, .conversation: nil
            }
        }

        var isColumn: Bool { [.kind, .day, .source, .subject].contains(self) }

        var ofDetail: String {
            func said(_ value: String) -> String { "(CASE WHEN \(ExperienceStore.detailJSONValid) THEN \(value) END)" }
            return switch self {
            case .kind, .source, .subject: rawValue
            case .day: "strftime('%Y-%m-%d', at, 'unixepoch', 'localtime')"
            case .conversation: ExperienceStore.detailConversation
            case .action: ExperienceStore.dispatchedAction
            case .status: said("""
                coalesce(row ->> '$.payload.status', row ->> '$.status',
                    CASE json_type(row, '$.outcome') WHEN 'text' THEN row ->> '$.outcome' END, row ->> '$.decision')
                """)
            case .did: said("coalesce(row ->> '$.payload.receipt.did', row ->> '$.payload.receipt.resultReceipt.did', row ->> '$.actAccount.did')")
            case .purpose, .model: said("row ->> '$.payload.\(rawValue)'")
            }
        }

        var ofExperience: String? {
            func outcome(_ field: String) -> String {
                """
                coalesce(CASE WHEN json_valid(experience.born) THEN json_extract(experience.born, '$.outcome.\(field)') END,
                    (SELECT json_extract(event.event, '$.outcome._0.\(field)') FROM event WHERE event.experience_id = experience.id
                        AND CASE WHEN json_valid(event.event) THEN json_type(event.event, '$.outcome') END = 'object'
                        ORDER BY event.seq DESC LIMIT 1))
                """
            }
            return switch self {
            case .kind: "experience.kind"
            case .day: "strftime('%Y-%m-%d', experience.at, 'localtime')"
            case .status: "(CASE WHEN experience.open THEN 'open' ELSE \(outcome("status")) END)"
            case .action: "(CASE WHEN experience.kind = 'act' THEN \(outcome("domain")) END)"
            case .source: "(CASE WHEN json_valid(born) THEN json_extract(born, '$.happening.door') END)"
            case .subject: """
                (CASE WHEN experience.kind = 'act' THEN \(ExperienceStore.actTurnKey)
                      WHEN json_valid(born) THEN json_extract(born, '$.happening.subject') END)
                """
            case .conversation, .did, .purpose, .model: nil
            }
        }
    }

    public struct Tally: Sendable {
        public struct Group: Sendable {
            public let value: String?
            public let count: Int
            public let first: String
            public let last: String
        }

        public let groups: [Group]
        public var count: Int { groups.reduce(0) { $0 + $1.count } }
        public var first: String? { groups.map(\.first).min() }
        public var last: String? { groups.map(\.last).max() }
    }

    public struct ExperienceQuery: Sendable {
        public var id: String?
        public var idPrefix: String?
        public var kind: Experience.Kind?
        public var openOnly = false
        public var conversation: String?
        public var facets: [Facet: String] = [:]
        public var subjectPrefix: String?
        public var about: String?
        package var namedSubjects: [SubjectNames] = []
        public var since: Date?
        public var until: Date?
        public var by: Facet?

        public init(id: String? = nil) { self.id = id }
    }

    package struct SubjectNames: Sendable {
        let names: String
        let prefix: String?
        let single: Bool

        init(exact: String) {
            names = exact
            prefix = nil
            single = true
        }

        package init(_ names: Set<String>, prefix: String? = nil) throws {
            self.names = try JSONValue.array(names.sorted().map(JSONValue.string)).serialize(pretty: false)
            self.prefix = prefix
            single = false
        }

        func matches(_ field: String, arguments: inout StatementArguments) -> String {
            arguments += [names]
            if single { return "\(field) = ?" }
            let exact = "\(field) IN (SELECT value FROM json_each(?))"
            guard let prefix else { return exact }
            arguments += [prefix, prefix]
            return "(\(exact) OR substr(\(field), 1, length(?)) = ?)"
        }
    }

    static func conditions(_ query: ExperienceQuery) -> (matching: String, arguments: StatementArguments) {
        var clauses: [String] = [], arguments = StatementArguments()
        if let id = query.id { clauses.append("experience.id = ?"); arguments += [id] }
        if let idPrefix = query.idPrefix {
            clauses.append("substr(experience.id, 1, length(?)) = ?")
            arguments += [idPrefix, idPrefix]
        }
        if let kind = query.kind { clauses.append("experience.kind = ?"); arguments += [kind.rawValue] }
        if query.openOnly { clauses.append("experience.open") }
        if let conversation = query.conversation {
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
        for (facet, value) in query.facets.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            if let field = facet.ofExperience { clauses.append("\(field) = ?"); arguments += [value] }
        }
        if let field = Facet.subject.ofExperience {
            if let prefix = query.subjectPrefix {
                clauses.append("substr(\(field), 1, length(?)) = ?")
                arguments += [prefix, prefix]
            }
            for names in query.namedSubjects + (query.about.map { [SubjectNames(exact: $0)] } ?? []) {
                let subject = names.matches(field, arguments: &arguments)
                let born = names.matches("e.value ->> '$.id'", arguments: &arguments)
                let later = names.matches("e.value ->> '$.id'", arguments: &arguments)
                clauses.append("""
                    (\(subject) OR EXISTS (
                        SELECT 1 FROM json_each(CASE WHEN json_valid(born) THEN born END, '$.claims') c,
                            json_each(c.value, '$.evidence') e WHERE \(born)
                    ) OR EXISTS (
                        SELECT 1 FROM event, json_each(CASE WHEN json_valid(event.event) THEN event.event END, '$.claim._0.evidence') e
                        WHERE event.experience_id = experience.id AND \(later)))
                    """)
            }
        }
        if let since = query.since { clauses.append("experience.at >= ?"); arguments += [NativeTimestampFormat.fractionalZulu(since)] }
        if let until = query.until { clauses.append("experience.at <= ?"); arguments += [NativeTimestampFormat.fractionalZulu(until)] }
        return (clauses.isEmpty ? "1" : clauses.joined(separator: " AND "), arguments)
    }

    static func tally(of experiences: ExperienceQuery, matching: String, arguments: StatementArguments, in db: Database) throws -> Tally {
        try tally(experiences.by, said: experiences.by?.ofExperience, first: "MIN(experience.at)", last: "MAX(experience.at)",
                  from: "experience WHERE " + matching, arguments: arguments, in: db)
    }

    static func tally(of details: DetailQuery, in db: Database) throws -> Tally {
        guard let found = try conditions(details) else { return Tally(groups: []) }
        func moment(_ at: String) -> String { "strftime('%Y-%m-%dT%H:%M:%fZ', \(at), 'unixepoch')" }
        var arguments = StatementArguments()
        let said = try details.by.map { try details.expression($0, arguments: &arguments) }
        return try tally(details.by, said: said, first: moment("MIN(at)"), last: moment("MAX(at)"),
                         from: "detail" + (found.clauses.isEmpty ? "" : " WHERE " + found.clauses.joined(separator: " AND ")),
                         arguments: arguments + found.arguments, in: db)
    }

    private static func tally(_ facet: Facet?, said: String?, first: String, last: String, from rows: String,
                              arguments: StatementArguments, in db: Database) throws -> Tally {
        Tally(groups: try Row.fetchAll(db, sql: """
            SELECT CAST(\(said ?? "NULL") AS TEXT) AS facet, COUNT(*) AS found, \(first) AS earliest, \(last) AS latest
            FROM \(rows) GROUP BY 1 ORDER BY \(facet == .day ? "facet" : "found") DESC, latest DESC
            """, arguments: arguments).map {
                Tally.Group(value: $0["facet"], count: $0["found"], first: $0["earliest"], last: $0["latest"])
            })
    }
}

extension ExperienceStore.DetailQuery {
    private func unknownEnd(_ calls: [String: String], arguments: inout StatementArguments) throws -> String {
        arguments += [String(decoding: try JSONEncoder().encode(calls), as: UTF8.self)]
        return """
            \(ExperienceStore.beginning) AND NOT EXISTS (
                SELECT 1 FROM json_each(?) AS live WHERE live.key = \(ExperienceStore.dispatchKey) AND live.value = detail.subject)
            """
    }

    private static let failedCommandExit = """
        (CASE WHEN kind = 'tool.dispatch' AND \(ExperienceStore.detailJSONValid) THEN
            CASE WHEN row ->> '$.payload.status' = 'ok'
                AND row ->> '$.payload.receipt.action' IN ('shell.run','shell.bash')
                AND row ->> '$.payload.receipt.preview' IS NOT 1
                AND row ->> '$.payload.receipt.resultReceipt.execution' IS NOT 'not_run'
                AND row ->> '$.payload.receipt.resultReceipt.result.execution' IS NOT 'not_run' THEN
                CASE WHEN json_type(row, '$.payload.receipt.resultReceipt.exit_code') = 'integer'
                    THEN nullif(row ->> '$.payload.receipt.resultReceipt.exit_code', 0)
                WHEN json_type(row, '$.payload.receipt.resultReceipt.result.exit_code') = 'integer'
                    THEN nullif(row ->> '$.payload.receipt.resultReceipt.result.exit_code', 0) END
            END END)
        """

    func expression(_ facet: ExperienceStore.Facet, arguments: inout StatementArguments) throws -> String {
        guard facet == .status, let liveCalls else { return facet.ofDetail }
        return """
            (CASE WHEN \(try unknownEnd(liveCalls, arguments: &arguments)) THEN 'unknown'
                WHEN \(Self.failedCommandExit) IS NOT NULL THEN 'failed' ELSE \(facet.ofDetail) END)
            """
    }

    func columns(arguments: inout StatementArguments) throws -> String {
        guard let liveCalls else { return ExperienceStore.detailColumns }
        return """
            seq, source, at, subject, kind, CASE WHEN \(try unknownEnd(liveCalls, arguments: &arguments))
                THEN json_set(row, '$.payload.status', 'unknown', '$.payload.receipt.status', 'unknown')
                WHEN \(Self.failedCommandExit) IS NOT NULL THEN json_set(row,
                    '$.payload.status', 'failed', '$.payload.dispatch_status', 'ok', '$.payload.command_exit', \(Self.failedCommandExit))
                WHEN typeof(row) <> 'blob' THEN row WHEN \(ExperienceStore.detailJSONValid) THEN json(row) END AS row, once
            """
    }
}
