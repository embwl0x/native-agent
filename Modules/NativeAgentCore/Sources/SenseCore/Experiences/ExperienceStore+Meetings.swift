import Foundation
import GRDB
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `ExperienceStore+Meetings.swift` | The asks the agent has met: only what the record does not hold is stored (each ask's vector, what was offered with it); everything else is joined from `heard`, `act` and the later work on a challenged object. The opening and the night read the same work, leaving out automatic acts, settlement and calls steered outside the audience. The same ask again is always met. An ask a memory served keeps its vector current however old it is. Letting a conversation go takes its meetings, and them out of the memories they were served by, and keeps them from being made again |

extension ExperienceStore {
    package static let joinedMessagePrefix = "joined:"

    package struct Asked: Sendable {
        package let heard: String
        package let conversation: String
        package let audience: String
        package var epoch: String?
        package var vector: [Float]?
        package var offered: [String]?

        package init(heard: String, conversation: String, audience: String, epoch: String? = nil, vector: [Float]? = nil, offered: [String]? = nil) {
            (self.heard, self.conversation, self.audience) = (heard, conversation, audience)
            (self.epoch, self.vector, self.offered) = (epoch, vector, offered)
        }
    }

    private static let besideAsks = 8
    private static let weighedAsks = 8_000
    private static let restingDays = 3.0
    private static let fading = 0.995

    static let actTurnKey = "(CASE WHEN json_valid(born) THEN json_extract(born, '$.cause[#-1]') END)"
    static let meetingSchema = """
        CREATE TABLE IF NOT EXISTS meeting (heard TEXT PRIMARY KEY NOT NULL, at TEXT NOT NULL, conversation TEXT NOT NULL,
                                            audience TEXT NOT NULL, epoch TEXT, vector BLOB, offered TEXT);
        CREATE INDEX IF NOT EXISTS meeting_audience ON meeting(audience, at);
        CREATE INDEX IF NOT EXISTS meeting_conversation ON meeting(conversation, at);
        CREATE INDEX IF NOT EXISTS experience_act_turn ON experience(\(actTurnKey)) WHERE kind = 'act';
        """

    private static func forgotten(_ conversation: String) -> String { "conversation:" + conversation }

    package func met(_ asks: [Asked]) throws {
        try write { db in
            for ask in asks {
                try db.execute(sql: """
                    INSERT INTO meeting (heard, at, conversation, audience, epoch, vector, offered)
                    SELECT e.id, e.at, :conversation, :audience, :epoch, :vector, :offered FROM experience e
                    WHERE e.id = :heard AND e.kind = 'heard'
                      AND NOT EXISTS (SELECT 1 FROM meeting gone WHERE gone.heard = :forgotten AND gone.at >= e.at)
                    ON CONFLICT(heard) DO UPDATE SET epoch = excluded.epoch, vector = excluded.vector,
                        offered = coalesce(excluded.offered, meeting.offered)
                    """, arguments: ["conversation": ask.conversation, "audience": ask.audience, "epoch": ask.epoch,
                                     "vector": ask.vector.map(Meeting.packed), "offered": try ask.offered.map(Self.text), "heard": ask.heard,
                                     "forgotten": Self.forgotten(ask.conversation)])
            }
        }
    }

    package func forgetMeetings(in conversation: String) throws {
        let now = NativeTimestampFormat.fractionalZulu(Date())
        try write { db in
            try db.execute(sql: "DELETE FROM served WHERE heard IN (SELECT heard FROM meeting WHERE conversation = ?)", arguments: [conversation])
            try db.execute(sql: "DELETE FROM meeting WHERE conversation = ?", arguments: [conversation])
            try db.execute(sql: "INSERT INTO meeting (heard, at, conversation, audience) VALUES (?, ?, ?, '')",
                           arguments: [Self.forgotten(conversation), now, conversation])
        }
        try refreshServed()
    }

    @concurrent package nonisolated func beside(_ vector: [Float], epoch: String, audience: String, besides heard: String) async throws -> Meeting.Beside {
        let resting = NativeTimestampFormat.fractionalZulu(Date().addingTimeInterval(-Self.restingDays * 86_400))
        return try await reading { db in
            let whose = "audience = :audience AND heard != :heard"
            let arguments: StatementArguments = ["audience": audience, "heard": heard]
            var query = VectorMath.CosineQuery(vector)
            let packed = Meeting.packed(vector)
            var ids: [String] = [], scores: [Double] = [], again: [Int] = []
            let kept = try Row.fetchCursor(db, sql: """
                SELECT heard, vector FROM meeting WHERE \(whose) AND epoch = :epoch AND vector IS NOT NULL
                ORDER BY at DESC LIMIT \(Self.weighedAsks)
                """, arguments: arguments + ["epoch": epoch])
            while let row = try kept.next() {
                let held: Data = row["vector"]
                if Meeting.same(held, packed) { again.append(ids.count) }
                ids.append(row["heard"])
                scores.append(query.score(packed: held))
            }
            let bar = VectorMath.chanceBar(among: ids.count), standings = VectorMath.standout(scores)
            let repeated = Set(again)
            let alike = ids.indices.filter { !repeated.contains($0) && standings[$0].map { $0 >= bar } == true }.sorted { scores[$0] > scores[$1] }
            let near = (again + alike).prefix(Self.besideAsks).map { ids[$0] }
            let rested = try Row.fetchAll(db, sql: """
                SELECT heard, at, offered FROM meeting WHERE \(whose) AND at > :resting ORDER BY at DESC LIMIT 200
                """, arguments: arguments + ["resting": resting])
            let lately = try String.fetchAll(db, sql: "SELECT heard FROM meeting WHERE \(whose) ORDER BY at DESC LIMIT \(Self.besideAsks)",
                                                   arguments: arguments)
            let used = try Self.calls(of: Array(Set(near + lately + rested.map { $0["heard"] as String })), audience: audience, in: db)
            var beside = Meeting.Beside(among: ids.count, closest: scores.max())
            for id in lately {
                for action in Set((used[id] ?? []).map(\.action)) { beside.lately[action, default: 0] += 1 }
            }
            var settled = Set<String>()
            for row in rested {
                let did = Set((used[row["heard"]] ?? []).map(\.action))
                let at = NativeTimestampFormat.parseISO8601FractionalFirst(row["at"]) ?? Date()
                let kept = pow(Self.fading, max(0, Date().timeIntervalSince(at)) / 300)
                for action in Set(try Self.names(row["offered"])).subtracting(did).subtracting(settled) {
                    beside.passed[action, default: 0] += kept
                }
                settled.formUnion(did)
            }
            beside.near = try Self.meetings(near, calls: used, in: db).sorted { $0.at > $1.at }
            return beside
        }
    }

    @concurrent package nonisolated func met(since: Date, through: Date, audience: String, limit: Int) async throws -> [Meeting] {
        try await reading { db in
            let asks = try Row.fetchAll(db, sql: """
                SELECT heard, offered FROM meeting WHERE audience = ? AND at > ? AND at <= ? ORDER BY at DESC
                """, arguments: [audience, NativeTimestampFormat.fractionalZulu(since), NativeTimestampFormat.fractionalZulu(through)])
            let ids: [String] = asks.map { $0["heard"] }
            let work = try Self.calls(of: ids, audience: audience, in: db)
            var longer: [String] = [], single: [String] = [], reused: [String] = []
            for (id, row) in zip(ids, asks) {
                guard let calls = work[id] else { continue }
                if Set(calls.map(\.action)).count > 1 { longer.append(id) }
                else if let call = calls.first, calls.count == 1, call.landed {
                    if try Self.names(row["offered"]).contains(call.action) { reused.append(id) }
                    else { single.append(id) }
                }
            }
            longer.sort { (work[$0]?.count ?? 0) > (work[$1]?.count ?? 0) }
            let short = reused + single
            let selected = Array(short.prefix(1)) + longer + Array(short.dropFirst())
            return try Self.meetings(Array(selected.prefix(limit)), calls: work, in: db).sorted { $0.at < $1.at }
        }
    }

    @concurrent package nonisolated func ask(_ id: String) async throws -> (at: Date, words: String)? {
        try await reading { db in
            guard try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM meeting WHERE heard = ?)", arguments: [id]) == true,
                  let heard = try Self.foldReadable(db, matching: "experience.id = ?", arguments: [id]).experiences.first,
                  let words = heard.face?.words, let at = NativeTimestampFormat.parseISO8601FractionalFirst(heard.at) else { return nil }
            return (at: at, words: words)
        }
    }

    private static func meetings(_ ids: [String], calls: [String: [Meeting.Call]], in db: Database) throws -> [Meeting] {
        guard !ids.isEmpty else { return [] }
        var found: [String: Meeting] = [:]
        _ = try foldReadable(db, matching: "experience.id IN (SELECT value FROM json_each(?))", arguments: [try text(ids)]) { id, heard in
            guard let words = heard.face?.words, let at = NativeTimestampFormat.parseISO8601FractionalFirst(heard.at) else { return }
            found[id] = Meeting(id: id, at: at, words: words, calls: calls[id] ?? [], ending: heard.outcome?.status)
        }
        return ids.compactMap { found[$0] }
    }

    @concurrent package nonisolated func priorResults(in conversation: String, before: Date, excluding: String) async throws -> [Meeting.Prior] {
        try await reading { db in
            let ids = try String.fetchAll(db, sql: """
                SELECT heard FROM meeting WHERE conversation = ? AND audience = 'user' AND at < ? AND heard != ?
                ORDER BY at DESC LIMIT 4
                """, arguments: [conversation, NativeTimestampFormat.fractionalZulu(before), excluding])
            let calls = try Self.calls(of: ids, audience: "user", in: db)
            var results: [Meeting.Prior] = []
            for turn in ids {
                let answers = try Self.foldReadable(db, matching: """
                    experience.id IN (SELECT id FROM experience WHERE kind = 'answer' AND \(Self.answerCauseKey) = ?)
                    """, arguments: [turn]).experiences
                for answer in answers where answer.steeredBy == [] {
                    guard let delivery = answer.owes["deliver:conversation"], delivery.phase == .accepted,
                          delivery.to == "conversation:" + conversation, delivery.evidence != nil,
                          let words = answer.face?.words.trimmedNonEmpty,
                          let at = NativeTimestampFormat.parseISO8601FractionalFirst(answer.at), at < before else { continue }
                    let producers = Set(answer.evidence.filter { $0.source == TurnTracePersistLane.source }.map(\.id))
                    results.append(.init(turn: producers.count == 1 ? producers.first : nil, id: answer.id, at: at, action: nil, words: words))
                }
                for call in (calls[turn] ?? []).reversed() where call.landed {
                    guard let at = NativeTimestampFormat.parseISO8601FractionalFirst(call.at), at < before else { continue }
                    let objects = call.made.prefix(3).map { "\($0.source)=\($0.id)" }.joined(separator: " ")
                    results.append(.init(turn: turn, id: call.id, at: at, action: call.action, words: call.action + " " + objects))
                }
            }
            return results
        }
    }

    private static func objects(of call: Meeting.Call) -> Set<Experience.Ref> {
        guard let dot = call.action.firstIndex(of: "."), call.action[..<dot] != "authored" else { return [] }
        let family = String(call.action[...dot])
        return Set(call.made.filter { ["id", "handle"].contains($0.source) && !$0.id.isEmpty }.map { .init(source: family + $0.source, id: $0.id) })
    }

    @concurrent package nonisolated func repairs(_ meetings: [Meeting], after challenges: [String: Date], audience: String) async throws -> [Meeting] {
        guard !challenges.isEmpty else { return meetings }
        return try await reading { db in
            try meetings.map { original in
                var meeting = original
                for call in original.calls {
                    guard let at = challenges[call.id] else { continue }
                    meeting.challenged.insert(call.id)
                    let objects = Self.objects(of: call)
                    guard call.landed, !objects.isEmpty else { continue }
                    let later = try String.fetchAll(db, sql: """
                        SELECT heard FROM meeting WHERE audience = ? AND conversation = (SELECT conversation FROM meeting WHERE heard = ?)
                            AND at >= ? ORDER BY at, heard
                        """, arguments: [audience, original.id, NativeTimestampFormat.fractionalZulu(at)])
                    for batch in stride(from: 0, to: later.count, by: 32) {
                        try Task.checkCancellation()
                        let ids = Array(later.dropFirst(batch).prefix(32))
                        let calls = try Self.calls(of: ids, audience: audience, in: db)
                        if let repair = ids.lazy.flatMap({ calls[$0] ?? [] }).first(where: {
                            $0.landed && $0.at > call.at && challenges[$0.id] == nil && !objects.isDisjoint(with: Self.objects(of: $0))
                        }) {
                            if !meeting.repairs.contains(repair) { meeting.repairs.append(repair) }
                            break
                        }
                    }
                }
                return meeting
            }
        }
    }

    private struct Act {
        let id: String
        let call: Meeting.Call
        let turn: String
        let parent: String?
        let looked: Bool
        let steeredBy: [String]?

        func counts(under steering: Set<String>) -> Bool { steeredBy.map { steering.isSuperset(of: $0) } ?? false }
    }

    private static func acts(of turns: [String], in db: Database) throws -> [Act] {
        guard !turns.isEmpty else { return [] }
        return try Row.fetchAll(db, sql: """
            SELECT id, at, \(actTurnKey) AS turn, json_extract(born, '$.outcome.domain') AS action, json_extract(born, '$.outcome.status') AS status,
                   json_extract(born, '$.outcome.effects') AS effects, json_extract(born, '$.steeredBy') AS steered,
                   CASE WHEN json_array_length(born, '$.cause') > 1 THEN json_extract(born, '$.cause[0]') END AS parent,
                   EXISTS (SELECT 1 FROM json_each(born, '$.evidence') e WHERE json_extract(e.value, '$.source') = '\(automaticSource)') AS looked,
                   (SELECT json_group_array(json(e.value)) FROM json_each(born, '$.claims') c, json_each(c.value, '$.evidence') e
                     WHERE json_extract(c.value, '$.claim') = 'changed') AS made
            FROM experience WHERE kind = 'act' AND \(actTurnKey) IN (SELECT value FROM json_each(?)) ORDER BY at, rowid
            """, arguments: [try text(turns)]).compactMap { row -> Act? in
                guard let action: String = row["action"], let status: String = row["status"] else { return nil }
                let steered: String? = row["steered"]
                let made: String = row["made"]
                let refs = try decoder.decode([Experience.Ref].self, from: Data(made.utf8))
                return Act(id: row["id"], call: .init(id: row["id"], at: row["at"], action: action, status: status, effects: row["effects"], made: refs),
                           turn: row["turn"], parent: row["parent"], looked: row["looked"], steeredBy: try steered.map(names))
            }
    }

    private static func calls(of turns: [String], audience: String, in db: Database) throws -> [String: [Meeting.Call]] {
        let steering = Meeting.steering(of: audience)
        let acts = try acts(of: turns, in: db).filter { !$0.looked && $0.counts(under: steering) }
        let doors = Set(acts.filter { $0.call.action == "app" }.map(\.id))
        let work = try acts.filter { act in
            if doors.contains(act.id) { return false }
            if let parent = act.parent { return doors.contains(parent) }
            guard act.call.action == "authored." + AbilityStore.turnDigestID || act.call.action == AbilityStore.turnDigestID else { return true }
            return try Bool.fetchOne(db, sql: """
                SELECT EXISTS (SELECT 1 FROM detail WHERE \(closingDispatch) AND \(receiptID) = ? AND subject = ?
                    AND length(row ->> '$.payload.invocationID') > 0 AND (row ->> '$.payload.automaticOrigin') IS NULL)
                """, arguments: [act.id, act.turn]) == true
        }
        return Dictionary(grouping: work, by: \.turn).mapValues { $0.map(\.call) }
    }

    @concurrent package nonisolated func unmet(since: Date, epoch: String, limit: Int) async throws -> [Experience] {
        try await reading { db in
            try Self.foldReadable(db, matching: """
                experience.id IN (
                    SELECT e.id FROM experience e LEFT JOIN meeting m ON m.heard = e.id
                    WHERE e.kind = 'heard' AND e.id NOT GLOB ? AND (e.at > ? OR e.id IN (SELECT heard FROM served)) AND NOT e.open AND (m.heard IS NULL OR m.vector IS NOT NULL AND m.epoch != ?)
                      AND json_valid(e.born)
                      AND NOT EXISTS (SELECT 1 FROM meeting gone
                                      WHERE gone.heard = json_extract(e.born, '$.owes.answer.to')
                                        AND gone.at >= e.at)
                    ORDER BY e.at DESC LIMIT ?)
                """, arguments: [Self.joinedMessagePrefix + "*", NativeTimestampFormat.fractionalZulu(since), epoch, limit]).experiences
        }
    }

    private static func names(_ text: String?) throws -> [String] {
        try text.map { try decoder.decode([String].self, from: Data($0.utf8)) } ?? []
    }

    private static func text<T: Encodable>(_ value: T) throws -> String {
        String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
    }
}
