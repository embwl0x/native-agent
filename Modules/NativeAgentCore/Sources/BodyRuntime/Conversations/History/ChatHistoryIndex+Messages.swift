import Foundation
import GRDB
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import Synchronization
// Blueprint: | `ChatHistoryIndex+Messages.swift` | Resolve scoped message and heard turn references against one transcript revision, keeping follow-up delivery marks and checking each speaker before an exchange can stand as the agent's own |

extension ChatHistoryIndex {
    typealias MessageTurn = ExperienceStore.MessageTurn

    @concurrent func messageTurn(_ asked: MessageTurn, exact: Bool = false) async throws -> MessageTurn {
        try await messageTurns([asked], exact: exact)[0]
    }

    @concurrent func cleanExchanges(_ exchanges: Set<String>) async throws -> Set<String> {
        var keys: [String] = [], asked: [MessageTurn] = []
        for key in exchanges {
            let path = key.split(separator: "/", maxSplits: 1).map(String.init)
            guard path.count == 2 else { continue }
            keys.append(key)
            asked.append(.init(path[1], session: path[0]))
        }
        let matches = try await messageTurns(asked, exact: true, own: true)
        var links: [String: String] = [:]
        for (key, match) in zip(keys, matches) where match.issue == nil { links[key] = match.turn }
        return try await ExperienceStore.at(dataRoot).cleanExchanges(links)
    }

    @concurrent func messageTurns(_ asked: [MessageTurn], conversation: String? = nil, exact: Bool = false,
                                  own: Bool = false) async throws -> [MessageTurn] {
        guard !asked.isEmpty else { return [] }
        let archive = try ChatSessionRetention.archiveTranscriptCatalog(dataRoot: dataRoot)
        let scoped = asked.compactMap { $0.session ?? conversation }
        let files: [(String, URL)]
        if scoped.count == asked.count {
            files = try Set(scoped).filter { conversation == nil || $0 == conversation }.flatMap { room in
                try ChatSessionRetention.transcriptFiles(dataRoot: dataRoot, sessionId: room, archived: archive.files)
            }
        } else {
            files = try ChatSessionRetention.transcriptFiles(dataRoot: dataRoot, archived: archive.files)
        }
        return try absorption.withLock { held in
            let (read, failed) = try manifests(of: files.map(\.1), &held)
            var rooms: [Int: String] = [:], missing = archive.unavailableSessionIDs
            for (room, file) in files {
                if let manifest = read[file] { rooms[manifest.file] = room }
                if failed[file] != nil { missing.insert(room) }
            }
            return try using(held.pool) { pool in
                try pool.read { db in
                    try Self.resolve(asked, conversation: conversation, exact: exact, own: own, rooms: rooms, missing: missing, in: db)
                }
            }
        }
    }

    private static func resolve(_ asked: [MessageTurn], conversation: String?, exact: Bool, own: Bool, rooms: [Int: String],
                                missing: Set<String>, in db: Database) throws -> [MessageTurn] {
        let find = try db.cachedStatement(sql: """
            SELECT h.file, h.ending, h.opening, h.turn, l.room, l.message_id, l.role, h.received
            FROM line l JOIN held h ON h.line = l.number
            WHERE l.message_id LIKE ? ESCAPE '!' AND l.role IN ('user', 'assistant')
            UNION
            SELECT h.file, h.ending, h.opening, h.turn, l.room, l.message_id, l.role, h.received
            FROM held h JOIN line l ON h.line = l.number
            WHERE h.turn = ? AND l.role = 'user' AND h.received IS NULL
            """)
        let group = try db.cachedStatement(sql: """
            SELECT l.message_id, l.timestamp, l.run_id, l.author, l.attribution, h.received, h.turn, h.clean, l.room
            FROM held h JOIN line l ON l.number = h.line
            WHERE h.file = ? AND h.opening = ? AND l.role IN ('user', 'assistant') ORDER BY h.ending
            """)
        return try asked.map { request -> MessageTurn in
            try Task.checkCancellation()
            let room = request.session ?? conversation
            var unresolved = request
            if let conversation, room != conversation {
                unresolved.issue = "missing in this scope"
                return unresolved
            }
            if room.map(missing.contains) ?? !missing.isEmpty {
                unresolved.issue = "transcript unavailable"
                return unresolved
            }
            let id = request.message
            let pattern = id.replacingOccurrences(of: "!", with: "!!").replacingOccurrences(of: "%", with: "!%")
                .replacingOccurrences(of: "_", with: "!_") + (exact ? "" : "%")
            let candidates = try Row.fetchAll(find, arguments: [pattern, own ? nil : id]).filter { row in
                guard let session = rooms[row["file"] as Int], room == nil || room == session,
                      row["room"] as String? == session else { return false }
                return !exact || row["message_id"] as String == id || !own && row["turn"] as String? == id
            }
            let named = candidates.filter { $0["message_id"] as String == id }
            let turns = candidates.filter { $0["turn"] as String? == id && $0["role"] as String == "user" && ($0["received"] as String?) == nil }
            let matches = !named.isEmpty ? named : !turns.isEmpty ? turns : candidates
            guard matches.count == 1, let match = matches.first else {
                unresolved.issue = matches.isEmpty ? "missing in this scope" : "ambiguous"
                return unresolved
            }
            let file: Int = match["file"]
            var result = MessageTurn(match["message_id"], session: rooms[file])
            guard let turn: String = match["turn"], let opening: Int = match["opening"] else {
                result.issue = "turn unknown"
                return result
            }
            result.turn = turn
            var additions: [MessageTurn.Addition] = []
            for row in try Row.fetchAll(group, arguments: [file, opening]) {
                if own, (row["clean"] as Bool?) != true || row["room"] as String? != result.session {
                    unresolved.issue = "steering unverified"
                    return unresolved
                }
                guard let received: String = row["received"] else { continue }
                if own {
                    let attribution: Data? = row["attribution"]
                    let speaker = try attribution.map { try JSONDecoder().decode(MessageAttribution.self, from: $0).speaker }
                    guard speaker == .owner || speaker == .myself else {
                        unresolved.issue = "speaker unverified"
                        return unresolved
                    }
                }
                if row["turn"] as String? == turn, row["room"] as String? == result.session {
                    additions.append(.init(message: row["message_id"], run: row["run_id"], author: row["author"],
                                           arrived: row["timestamp"], confirmed: received.trimmedNonEmpty))
                }
            }
            if !additions.isEmpty { result.additions = additions }
            return result
        }
    }
}
