import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `PhonePositions.swift` | `PhonePositions`: where the phone finds things in one revision of a conversation, worked out once for that revision: the rows it shows and the print of the saved lines each is drawn from, the place the newest line that does not read is told at, and the cards. The rows someone names open only those rows |

final class PhonePositions: Sendable {
    let retry: (answer: String, question: String)?
    private let gap: Int?
    private let session: String
    private let lines: [StandingTranscript.Line]
    private let visible: [Int]
    private let cardRows: [Int]
    private let cardIndex: [Int: Int]

    init(_ lines: [StandingTranscript.Line], of session: String) {
        func reads(_ line: StandingTranscript.Line) -> Bool { line.message.map { !$0.role.isEmpty && !$0.timestamp.isEmpty } ?? false }
        let gap = lines.lastIndex { $0.isUnread || $0.message != nil && !reads($0) }
        var visible: [Int] = [], cardRows: [Int] = [], cardIndex: [Int: Int] = [:]
        for (position, line) in lines.enumerated() {
            if position == gap { visible.append(position) }
            guard reads(line), let row = line.message else { continue }
            let origin = row.facts["origin"]?.objectValue
            if origin?["agent"] != .string("self") || origin?["authored"] != .string("agent") || origin?["surface"] != .string(Happening.stream) {
                visible.append(position)
            }
            if row.isCard {
                cardIndex[position] = cardRows.count
                cardRows.append(position)
            }
        }
        let target = ExchangeRuns.retry(count: lines.count) { index in
            lines[index].message.map { ExchangeRuns.Row($0, in: session) }
        }
        if let target, let first = target.questions.first, (gap ?? -1) < first, let question = lines[first].savedID,
           let answer = lines[target.answer].savedID, let user = lines[first].message, user.row.hasAttachments || !user.content.isEmpty {
            retry = (answer, question)
        } else { retry = nil }
        self.lines = lines
        self.session = session
        self.gap = gap
        self.visible = visible
        self.cardRows = cardRows
        self.cardIndex = cardIndex
    }

    var isEmpty: Bool { lines.isEmpty }
    var visibleRows: [(at: Int, id: String, print: UInt64)] {
        visible.enumerated().compactMap { index, position in
            if position == gap { return (index, TranscriptGap.id(in: session), lines[..<position].last { $0.message != nil }?.row?.row.print ?? 0) }
            guard let id = lines[position].savedID else { return nil }
            var mark = lines[position].row?.row.print ?? 0
            if let card = cardIndex[position], card + 1 < cardRows.count {
                mark = mark &* 31 &+ (lines[cardRows[card + 1]].row?.row.print ?? 0)
            }
            if let retry, retry.answer == id {
                for byte in retry.question.utf8 { mark = mark &* 31 &+ UInt64(byte) }
            }
            return (index, id, mark)
        }
    }

    func card(_ id: String) -> HistoryChatMessage? {
        cardRows.lazy.compactMap { self.lines[$0].row }.first { $0.row.interactionID == id }
    }

    func rows(_ wanted: [Int], sessionID: String, lifeID: String, keeping: Bool) throws -> TranscriptsFacade.PhoneTranscriptPage {
        var page = TranscriptsFacade.PhoneTranscriptPage()
        var read: [Int: [String: JSONValue]] = [:]
        func opened(_ position: Int) throws -> [String: JSONValue] {
            if let hit = read[position] { return hit }
            guard let row = lines[position].row else { throw CocoaError(.fileReadCorruptFile) }
            let fields = try row.row.saved(keeping: keeping)?.objectValue ?? [:]
            read[position] = fields
            return fields
        }
        func repeatKey(_ index: Int) throws -> String? {
            guard cardRows.indices.contains(index) else { return nil }
            let saved = JSONValue.object(try opened(cardRows[index]))
            return (try? TurnRunner.checkedInlineInteraction(in: saved, lifeID: lifeID)).flatMap(InlineInteractionCoordinator.answeredRepeatKey)
        }
        func unread(_ position: Int, id: String) -> ChatMessage {
            ChatMessage(id: id, sessionId: session, role: "system", content: TranscriptGap.words,
                        createdAt: lines[...position].last { $0.message != nil }?.row?.timestamp ?? "")
        }
        for position in wanted.lazy.map({ self.visible[$0] }) {
            if position == gap {
                page.messages.append(unread(position, id: TranscriptGap.id(in: session)))
                continue
            }
            let fields = try opened(position)
            guard var message = try? ChatMessage(row: fields) else {
                page.messages.append(unread(position, id: lines[position].savedID ?? ""))
                continue
            }
            message.sessionId = sessionID
            page.messages.append(message)
            guard let card = cardIndex[position],
                  let pair = InlineInteractionCoordinator.interactionsByRow(in: [.object(fields)], lifeID: lifeID).first
            else { continue }
            if let key = InlineInteractionCoordinator.answeredRepeatKey(pair.interaction) {
                if try repeatKey(card + 1) == key { continue }
                var first = card
                while first > 0, try repeatKey(first - 1) == key { first -= 1 }
                if first < card { page.cards.counts[pair.interaction.id] = card - first + 1 }
            }
            page.cards.pairs.append(pair)
        }
        return page
    }
}
