import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ContactConversationReads+Lines.swift` | One contact's or helper's messages in the order they were written, each of mine with the standing of its own exchange: the newest ones, and back to each message still out, a page of them for a contact whose thread is looked at, or all of them once it is read further back |

struct ContactSends {
    let ledger: [String: AgentMessageStanding.Kept]
    let issue: String?
    let working: Set<String>
    let dotAvailable: Bool

    func standing(of line: ContactThread.Line, to contact: AgentContactPresentation, answered: Set<String>, last: Bool) -> AgentMessageStanding? {
        if contact.dot { return last ? .dot(contact.name, heard: line.sendID != nil, available: dotAvailable) : nil }
        guard let send = line.sendID else {
            return line.fetched ? AgentMessageStanding(departure: .left, heard: true, answer: .unasked, contact: contact.name) : nil
        }
        if let issue { return .unread(contact.name, answered: answered.contains(send), fetched: line.fetched, why: issue) }
        return .of(send, kept: ledger[send], line: line, contact: contact.name, answered: answered.contains(send),
                   working: working.contains(send))
    }
}

extension AgentContactThreads {
    static func out(_ records: [AgentConversationRecord], heldAnswers: Set<String>, working: Set<String>) -> Set<String> {
        Set(records.flatMap { record in
            (record.exchanges ?? []).filter { exchange in
                let standing = AgentMessageStanding.of(exchange, in: record, contact: record.name,
                                                        answered: heldAnswers.contains(exchange.id), working: working.contains(exchange.id))
                return standing.awaited || exchange.turn != nil && exchange.byPerson != true && [.approval, .held].contains(standing.departure)
            }.map(\.id)
        })
    }

    static func contactLines(_ contact: AgentContactPresentation, root: URL, identity: AgentContactIdentity, transcripts: [(String, URL)], to reach: Reach,
                             reaching out: Set<String>, sends: ContactSends, heldAnswers: Set<String>) throws
        -> (lines: [AgentContactThreadLine], reach: Reach) {
        let owner = String(contact.id.dropFirst(5)), said: [ContactThread.Line]
        var reached = reach
        switch reach {
        case .last: said = try ContactThread.newestLines(dataRoot: root, owner: owner, reaching: out, identity: identity, transcripts: transcripts)
        case .page:
            let page = try ContactThread.newestPage(of: pageLines * 2, dataRoot: root, owner: owner, reaching: out, identity: identity, transcripts: transcripts)
            said = page.lines
            if page.isWhole { reached = .whole }
        case .whole: said = try ContactThread.mergedLines(dataRoot: root, owner: owner, identity: identity, transcripts: transcripts)
        }
        let answered = heldAnswers.union(said.compactMap(\.answers))
        let lines = once(said.enumerated().map { index, row in
            var line = AgentContactThreadLine(id: row.metadata["personMessageID"]?.stringValue ?? row.id,
                                              fromAgent: row.mine, text: row.text, at: row.date, byPerson: row.byPerson,
                                              door: row.door, fetched: row.fetched, session: row.session, views: row.views)
            line.answers = row.answers
            if row.mine {
                line.sendID = row.sendID
                line.turn = row.sendID.flatMap { sends.ledger[$0]?.exchange.turn }
                line.standing = sends.standing(of: row, to: contact, answered: answered, last: index == said.count - 1)
            }
            return line
        })
        return (lines, reached)
    }

    static func helperLines(_ records: [AgentConversationRecord], working: Set<String>) -> [AgentContactThreadLine] {
        var written: [(line: AgentContactThreadLine, place: Date)] = []
        for record in records {
            let history = record.exchanges ?? [], receipt = record.retainedReply
            for exchange in history {
                let current = exchange.id == record.operationID
                let retained = exchange.reply == nil && current && record.phase != "sending" ? receipt?.text : nil
                if let prompt = exchange.prompt, !prompt.isEmpty {
                    var line = AgentContactThreadLine(id: exchange.personMessageID ?? exchange.id + ":sent", fromAgent: true,
                                                      text: prompt, at: exchange.sentAt, byPerson: exchange.byPerson == true)
                    line.sendID = exchange.id
                    line.turn = exchange.turn
                    line.standing = .of(exchange, in: record, contact: record.name, answered: retained != nil && !record.peerRefused,
                                        working: working.contains(exchange.id))
                    written.append((line, exchange.sentAt))
                }
                if let reply = exchange.reply ?? retained, !reply.isEmpty {
                    var line = AgentContactThreadLine(id: exchange.id + ":reply", fromAgent: false, text: reply, at: exchange.settledAt,
                                                      resultID: current ? receipt?.resultID : exchange.resultID)
                    line.answers = exchange.id
                    written.append((line, exchange.settledAt ?? exchange.sentAt))
                }
            }
            if history.isEmpty, let receipt {
                let at = record.sendEvidence["replied_at"]?.stringValue.flatMap(NativeTimestampFormat.parseISO8601FractionalFirst)
                written.append((AgentContactThreadLine(id: record.id + ":reply", fromAgent: false, text: receipt.text, at: at,
                                                       resultID: receipt.resultID), at ?? record.updatedAt))
            }
        }
        return once(written.sorted { $0.place < $1.place }.map(\.line))
    }

    private static func once(_ lines: [AgentContactThreadLine]) -> [AgentContactThreadLine] {
        var later: Set<String> = []
        return Array(lines.reversed().filter { later.insert($0.id).inserted }.reversed())
    }
}
