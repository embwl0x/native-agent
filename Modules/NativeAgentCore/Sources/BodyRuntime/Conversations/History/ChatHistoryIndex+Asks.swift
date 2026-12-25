import Foundation
import GRDB
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import Synchronization
// Blueprint: | `ChatHistoryIndex+Asks.swift` | The last verified user exchange in each direct chat from its own transcript membership |

extension ChatHistoryIndex {
    func asks() throws -> Presences.Reading {
        guard try MemoryPolicyGate.crossSessionRecallEnabled(dataRoot: dataRoot) else { return .init() }
        let index = try ChatSessionIndexFile.snapshot(at: DataRootPaths.chatSessionIndex(in: dataRoot))
        let rooms = index.sessionConversation
        let owner = TurnRunner.telegramOwnerId(dataRoot: dataRoot)
        let files = try ChatSessionRetention.transcriptFiles(dataRoot: dataRoot, archived: [:]).filter {
            rooms.kind($0.0)?.isPersonConversation == true && !rooms.isHelper($0.0)
        }
        return try absorption.withLock { held in
            let (current, failed) = try manifests(of: files.map(\.1), &held)
            return try using(held.pool) { pool in try pool.read { db in
                var result = Presences.Reading()
                for (id, info) in index.byID where rooms.isHelper(id) {
                    guard let helper = info["helperID"]?.nonblankString else { continue }
                    let launcher = "helper " + String(Told(helper).text.prefix(12))
                    result.presences.append(Presence(peer: "", name: "My chat", session: id, standing: .unknown, known: .chat, launcher: launcher))
                }
                if !failed.isEmpty { result.unread["Chat"] = "Some conversations could not be read." }
                let exchange = try db.cachedStatement(sql: """
                    SELECT h.clean, l.role, l.message_id, l.room, l.raw_content, h.closing, h.settled,
                           l.instant, l.author, l.route, l.mechanical, l.valid, l.shape
                    FROM held h JOIN line l ON l.number = h.line
                    WHERE h.file = ? AND l.role IN ('assistant','user') AND h.opening = (
                        SELECT m.opening FROM held m JOIN line u ON u.number = m.line
                        WHERE m.file = ? AND u.shape = 2 AND u.valid = 1 AND u.role = 'user' AND u.mechanical = 0
                        ORDER BY m.ending DESC LIMIT 1
                    )
                    ORDER BY h.ending
                    """)
                for (room, url) in files {
                    guard let file = current[url]?.file, let info = index.byID[room] else { continue }
                    let lines = try Row.fetchAll(exchange, arguments: [file, file])
                    let telegram = SessionStrand.telegramAuthor(in: info, owner: owner)
                    guard lines.allSatisfy({ line in
                        guard (line["clean"] as Bool?) == true, (line["room"] as String? ?? room) == room else { return false }
                        guard line["role"] as String == "user" else { return true }
                        guard line["valid"] as Bool, line["shape"] as Int == 2, !(line["mechanical"] as Bool),
                              let author = line["author"] as String? else { return false }
                        return line["route"] as String? == "telegram" ? author == telegram : author == ToolDispatcher.ownerAuthor
                    }) else { continue }
                    let requests = lines.filter { $0["role"] as String == "user" }
                    guard let first = requests.first, let id = first["message_id"] as String?,
                          let at = first["instant"] as Double? else { continue }
                    let title = info["title"]?.nonblankString
                    var here = Presence(peer: "", name: "My chat", session: room, title: Presence.kept(title, 240),
                                        standing: .unknown, since: Date(timeIntervalSince1970: at), known: .chat)
                    here.request = Presence.kept(first["raw_content"])
                    let additions = requests.dropFirst().compactMap { $0["raw_content"] as String? }
                    here.progress = Presence.kept(additions.joined(separator: " · "))
                    here.exchange = .init(id: id, askedAt: here.since, by: "user")
                    if let last = lines.last, last["role"] as String == "assistant", (last["closing"] as Bool?) == true,
                       let settled = first["settled"] as Double? {
                        here.exchange.reply = last["message_id"]
                        here.stopped = Date(timeIntervalSince1970: settled)
                        here.exchange.endedAt = here.stopped
                        here.ended = .answered
                        here.exchange.lastWords(last["raw_content"])
                    }
                    result.presences.append(here)
                }
                return result
            } }
        }
    }
}
