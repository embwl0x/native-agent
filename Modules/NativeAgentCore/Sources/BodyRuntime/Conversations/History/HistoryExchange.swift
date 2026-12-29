import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `HistoryExchange.swift` | A transcript revision's exchange membership by line, its closing reply or unfinished work, and the exchanges on either side. A shared line can have a different answer in another revision |

struct HistoryExchange {
    struct Link: Sendable, Equatable {
        let opening: Int
        var closing: Bool?
        var question: String?
        var settled: Double?
        var turn: String?
        var received: String?
        var clean: Bool?
    }

    static func links(in transcript: StandingTranscript) throws -> [UInt64: Link] {
        let ends = Dictionary(transcript.lines.compactMap { line in
            line.message.map { ($0.mark, line.end) }
        }, uniquingKeysWith: min)
        let runs = ExchangeRuns(transcript.replay.messages)
        let moments = try transcript.moments(using: runs)
        func member(_ row: HistoryChatMessage, opening: Int) -> Link {
            var link = Link(opening: opening)
            if row.role == "user" || row.role == "assistant" {
                link.turn = runs.turn(row)
                link.clean = ConversationHistory.unsteered(row.facts)
                if row.role == "user", let receipt = ExchangeLineage.Receipt(row.facts), receipt.run != SessionStrand.run(row) {
                    link.received = receipt.confirmed ?? ""
                }
            }
            return link
        }
        var links: [UInt64: Link] = [:]
        for moment in moments {
            guard let first = moment.rows.first, let opening = ends[first.mark], let last = moment.rows.last else { continue }
            for row in moment.rows {
                var link = member(row, opening: opening)
                if row.mark == last.mark { link.closing = moment.closing }
                if row.mark == first.mark {
                    link.question = moment.run
                    link.settled = moment.settled?.timeIntervalSince1970
                }
                links[row.mark] = link
            }
        }
        let settled = Set(moments.map(\.run))
        var started: [String: Int] = [:]
        for row in transcript.replay.messages where links[row.mark] == nil {
            guard let run = runs.exchange(row), !settled.contains(run),
                  !row.replayShape.isInlineCardPlaceholder, let end = ends[row.mark] else { continue }
            if started[run] == nil { started[run] = end }
            links[row.mark] = member(row, opening: started[run] ?? end)
        }
        return links
    }

    struct Group {
        var lines: [Int] = []
        var answer: Int?
        var incomplete: Bool?
    }

    private(set) var groups: [Group] = []
    private var membership: [Int: Int] = [:]

    init(_ manifest: ChatHistoryIndex.Manifest, opening: Int? = nil) {
        var openings: [Int: Int] = [:]
        for row in manifest.rows {
            guard let line = row.line else { continue }
            let key = row.opening ?? row.ending
            if let opening, opening != key { continue }
            let index = openings[key] ?? groups.count
            if index == groups.count {
                groups.append(Group(incomplete: row.opening == nil ? nil : true))
                openings[key] = index
            }
            groups[index].lines.append(line)
            if let whole = row.closing {
                groups[index].answer = line
                groups[index].incomplete = !whole
            }
            membership[line] = index
        }
    }

    subscript(_ line: Int) -> Group? { membership[line].map { groups[$0] } }

    func adjacent(to line: Int, eligible: (Int) -> Bool) -> [Int] {
        guard let index = membership[line] else { return [] }
        let before = groups[..<index].reversed().first { $0.lines.contains(where: eligible) }
        let after = groups.dropFirst(index + 1).first { $0.lines.contains(where: eligible) }
        return [before, after].compactMap { $0 }.flatMap { group in
            let lines = group.lines.filter(eligible)
            return lines.count > 2 ? [lines[0], lines[lines.count - 1]] : lines
        }
    }
}
