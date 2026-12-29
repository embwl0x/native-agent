import Foundation
import GRDB
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ContactReplyReads.swift` | Which replies a contact has fetched and how much of each, one row for each run beside the conversations, found by its session |

public enum ContactReplyReads {
    struct Read: Codable, Sendable, Equatable {
        let session: String
        let request: String
        let run: String
        let at: Date
        let final: Bool?
        let textDigest: String?
        let delivered: [Range<Int>]?
        let deliveredBytes: [Range<Int>]?

        func byteCoverage(in text: String) -> RangeSet<Int> {
            if let deliveredBytes { return RangeSet(deliveredBytes) }
            let ranges: [Range<Int>] = (delivered ?? []).compactMap { range in
                guard range.lowerBound >= 0,
                      let start = text.index(text.startIndex, offsetBy: range.lowerBound, limitedBy: text.endIndex),
                      let end = text.index(start, offsetBy: range.count, limitedBy: text.endIndex) else { return nil }
                return text[..<start].utf8.count..<text[..<end].utf8.count
            }
            return RangeSet(ranges)
        }
    }

    static func finalRuns(_ root: URL, sessions: Set<String>) throws -> [String: Set<String>] {
        guard !sessions.isEmpty else { return [:] }
        return try AgentConversationStore(dataRoot: root).reading { db in
            let marks = try db.makeStatement(sql: "SELECT run FROM fetched WHERE session = ? AND final = 1")
            return try sessions.reduce(into: [:]) { found, session in
                let runs = Set(try String.fetchAll(marks, arguments: [session]))
                if !runs.isEmpty { found[session] = runs }
            }
        } ?? [:]
    }

    static func put(_ read: Read, in db: Database) throws {
        func ranges(_ value: [Range<Int>]?) throws -> String? {
            try value.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }
        }
        try db.execute(sql: """
            INSERT OR REPLACE INTO fetched(session, request, run, at, final, digest, bytes, characters) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            """, arguments: [read.session, read.request, read.run, read.at.timeIntervalSinceReferenceDate, read.final, read.textDigest,
                             try ranges(read.deliveredBytes), try ranges(read.delivered)])
    }

    private static func kept(_ session: String, _ request: String, _ run: String, in db: Database) throws -> Read? {
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM fetched WHERE session = ? AND request = ? AND run = ?",
                                         arguments: [session, request, run]) else { return nil }
        func ranges(_ column: String) throws -> [Range<Int>]? {
            let text: String? = row[column]
            return try text.map { try JSONDecoder().decode([Range<Int>].self, from: Data($0.utf8)) }
        }
        return Read(session: session, request: request, run: run, at: Date(timeIntervalSinceReferenceDate: row["at"]), final: row["final"],
                    textDigest: row["digest"], delivered: try ranges("characters"), deliveredBytes: try ranges("bytes"))
    }

    struct Artifact: Sendable {
        let digest: String
        let size: Int
        let bytes: Range<Int>
        let prose: Bool
    }

    static func record(dataRoot: URL, session: String, request: String, run: String, artifact: Artifact) -> Bool {
        record(dataRoot: dataRoot, session: session, request: request, run: run, text: "",
               digest: "artifact:" + artifact.digest, size: artifact.size, delivered: RangeSet(artifact.bytes))
    }

    public static func record(dataRoot: URL, session: String, request: String, run: String,
                              text: String, delivered: RangeSet<Int>) {
        _ = record(dataRoot: dataRoot, session: session, request: request, run: run, text: text,
                   digest: SHA256Hex.of(Data(text.utf8)), size: text.utf8.count, delivered: delivered)
    }

    private static func record(dataRoot: URL, session: String, request: String, run: String,
                               text: String, digest: String, size: Int, delivered: RangeSet<Int>) -> Bool {
        guard !session.isEmpty, !request.isEmpty, !run.isEmpty else { return false }
        let complete = 0..<size
        do {
            return try AgentConversationStore(dataRoot: dataRoot).writing { db in
                let saved = try kept(session, request, run, in: db)
                if saved?.final == true { return false }
                let previous = saved.flatMap { $0.textDigest == digest ? $0 : nil }
                let merged = (previous?.byteCoverage(in: text) ?? RangeSet()).union(delivered)
                let final = complete.isEmpty || merged.ranges.first == complete
                let coverage = final ? nil : Array(merged.ranges)
                if previous?.deliveredBytes == coverage, previous?.final == final { return final }
                try put(Read(session: session, request: request, run: run, at: Date(), final: final, textDigest: digest,
                             delivered: nil, deliveredBytes: coverage), in: db)
                return final
            }
        } catch {
            nativeLog("ContactReplyReads: a fetched reply was not marked read; it may be told again: %@", error.localizedDescription)
            return false
        }
    }
}
