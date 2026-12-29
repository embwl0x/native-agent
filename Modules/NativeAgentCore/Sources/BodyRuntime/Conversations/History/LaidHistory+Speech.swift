import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `LaidHistory+Speech.swift` | Speech at the user’s doors in time order and the direct exchanges the user carried forward |

extension LaidHistory {
    struct Speech: Sendable {
        typealias Line = SessionHistoryPromptRenderer.Renderable

        struct Utterance: Sendable {
            let line: Line
            let at: Date
            let quotable: Bool

            init?(_ row: HistoryChatMessage, shown: Line) {
                let facts = row.facts
                guard let at = row.recordedDate, let room = row.session, row.row.savedSession == room,
                      row.row.isMessage, !row.isCard, !row.row.line.isWorkCopy, !shown.isTool, !shown.isMoment,
                      shown.incompleteReplyLabel == nil, !shown.spoken.allSatisfy(\.isWhitespace),
                      SessionStrand.run(row) != nil, facts["unattested"] == nil, facts["partial"] == nil,
                      facts["byPerson"] == nil, facts["awaitingConsumption"] == nil,
                      facts["untrusted_sources"]?.arrayValue != nil else { return nil }
                let author = MessageAttribution.recorded(in: facts)
                let mechanical = facts[CognitiveMechanicalRowKind.metadataKey]
                if row.role == "user" {
                    guard mechanical == nil, author?.speaker == .owner, row.row.line.human else { return nil }
                } else {
                    guard row.role == "assistant", author == nil || author?.speaker == .myself,
                          facts["completionState"] == nil || facts["completionState"] == .string("completed") else { return nil }
                    if let mechanical {
                        guard mechanical == .string(CognitiveMechanicalRowKind.attentionNotice.rawValue),
                              row.row.savedSource.flatMap(ProactiveSpeechCaller.init(rawValue:)) != nil else { return nil }
                    } else {
                        guard author?.speaker == .myself || facts["answerFor"]?.nonblankString != nil else { return nil }
                    }
                }
                self.line = shown
                self.at = at
                quotable = row.row.line.steeredBy.isEmpty && facts["untrusted_sources"] == .array([])
            }
        }

        private struct Spoken: Sendable {
            let index: Int
            let at: Date
        }

        private struct Exchange: Sendable {
            let question: Spoken
            var answer: Spoken?
        }

        private struct Pair: Sendable {
            let question: Int
            let mine: Int
            let theirs: Spoken
        }

        private var last: [String: Exchange] = [:]
        private var directAnswers: [Exchange] = []
        private var heard: [Utterance] = []
        private var ordered = true
        private var pairs: [Pair] = []
        private var passages = HistoryPassages()

        var heldBytes: Int {
            last.count * 128 + heard.capacity * MemoryLayout<Utterance>.stride
                + directAnswers.capacity * MemoryLayout<Exchange>.stride
                + pairs.capacity * MemoryLayout<Pair>.stride + passages.heldBytes
        }

        mutating func admit(_ row: HistoryChatMessage, shown: Line?, among lines: [Line]) {
            if let said = row.foldedReply ?? shown.flatMap({ Utterance(row, shown: $0) }) {
                if let last = heard.last, last.at > said.at { ordered = false }
                heard.append(said)
            }
            guard let room = row.session, row.role == "user" || row.role == "assistant" else { return }
            let previous = last.removeValue(forKey: room)
            guard let shown, let at = row.recordedDate, row.row.savedSession == room,
                  row.row.isMessage, !row.row.line.isWorkCopy, !shown.isTool, !shown.isMoment,
                  shown.hand == nil, shown.incompleteReplyLabel == nil, !row.row.hasAttachments,
                  let run = row.savedRunID, !run.isEmpty, Self.direct(row) else { return }
            let here = Spoken(index: lines.count, at: at)
            if row.role == "user" {
                guard previous.map({ lines[$0.question.index].runId != run }) ?? true else { return }
                last[room] = Exchange(question: here)
                if let previous, let answer = previous.answer, answer.at <= at,
                   let words = Self.continuation(row, shown, after: lines[answer.index], asked: lines[previous.question.index], room: room) {
                    pairs.append(Pair(question: previous.question.index, mine: answer.index, theirs: here))
                    passages.admit([words])
                }
            } else {
                guard var previous, previous.answer == nil, previous.question.at <= at,
                      lines[previous.question.index].runId == run else { return }
                previous.answer = here
                last[room] = previous
                directAnswers.append(previous)
            }
        }

        private static func direct(_ row: HistoryChatMessage) -> Bool {
            let facts = row.facts
            guard row.row.line.steeredBy.isEmpty, !row.row.line.contact, facts["untrusted_sources"] == .array([]), facts["origin"] == nil,
                  facts["byPerson"] == nil, facts["mechanicalKind"] == nil, facts["unattested"] == nil,
                  facts["attachments"] == nil, facts["workingCommentaryChars"] == nil,
                  facts[DraftRevision.key] == nil, facts[FramedReply.key] == nil,
                  facts["awaitingConsumption"] == nil, facts["earlierRunIds"] == nil, facts["partial"] == nil,
                  facts[MessageDelivery.key] == nil || ExchangeLineage.Receipt(facts)?.run == row.savedRunID,
                  let author = MessageAttribution.recorded(in: facts),
                  author.relay.contactID == nil, author.relay.via == nil,
                  ["chat", "ios", "telegram"].contains(author.relay.surface) else { return false }
            if row.role == "user" { return author.speaker == .owner }
            return author.speaker == .myself && facts["completionState"] == .string("completed")
        }

        private static func continuation(_ user: HistoryChatMessage, _ response: Line, after answer: Line,
                                         asked question: Line, room: String) -> HistoryPassages.Words? {
            let mine = answer.content, theirs = response.content
            guard mine.utf8.count + theirs.utf8.count <= 660, mine.count + theirs.count <= 165,
                  question.content.utf8.count <= 4_800, response.searchedWords == theirs, question.searchedWords == question.content,
                  [mine, theirs].allSatisfy(plain) else { return nil }
            if let raw = user.facts[MessageViewpoint.key] {
                guard let view = (try? raw.decoded(as: MessageViewpoint.self))?.checked(in: room),
                      view.answer == answer.messageID || view.answer == NativeAgentEngine.phoneMessageID(answer.messageID),
                      (view.revision?.from ?? 0) == 0,
                      CrossedMessage.visiblePrefix(of: mine, in: view) == mine else { return nil }
            }
            let reply = Set(HistoryPassages.terms(theirs))
            let given = Set(HistoryPassages.terms(mine))
            guard !reply.isDisjoint(with: given), !reply.isSubset(of: given) else { return nil }
            let earlier = Set(HistoryPassages.terms(question.content))
            let carried = reply.intersection(given).subtracting(earlier)
            guard carried.contains(where: { $0.utf8.count >= 4 }) else { return nil }
            let cues = RecallLexicalNormalization.tellingWords(theirs).filter { word in
                earlier.isDisjoint(with: HistoryPassages.terms(word))
            }
            let words = HistoryPassages.Words(cues.joined(separator: " "))
            let fresh = Set(words.terms.keys)
            guard !fresh.subtracting(given).isEmpty, !fresh.isDisjoint(with: tellingTerms(mine)) else { return nil }
            return words
        }

        private static func plain(_ words: String) -> Bool {
            let lower = words.lowercased()
            return !words.contains(where: \.isNewline) && !lower.hasPrefix(">")
                && !["“", "”", "\"", "`", "http://", "https://", "system:", "assistant:", "user message:", "[from:"].contains(where: lower.contains)
        }

        private static func tellingTerms(_ text: String) -> Set<String> {
            Set(HistoryPassages.terms(RecallLexicalNormalization.tellingWords(text).joined(separator: " ")))
        }

        func read(_ lines: [Line], rooms: Set<String>, scope: String, message: String, at now: Date,
                  context: ContextPreparedTurn?) -> CognitiveSubstrate.Sound {
            var speech: [CognitiveSubstrate.Sound.Speech] = []
            var seen = Set<HistoryPlace>()
            var replies = 0
            let byTime = ordered ? heard : heard.sorted { $0.at < $1.at }
            for place in byTime.reversed() where place.at <= now {
                let line = place.line
                guard let room = line.conversation, rooms.contains(room), seen.insert(line.place).inserted else { continue }
                let mine = line.role == "assistant"
                speech.append((mine, line.spoken, place.at, place.quotable))
                if mine { replies += 1 }
                if replies == CognitiveSubstrate.Sound.reach { break }
            }
            let pair = recalled(in: lines, rooms: rooms, message: message, at: now)
            return CognitiveSubstrate.Sound(scope: scope, exchange: pair, recent: speech, message: message, at: now, context: context)
        }

        private func recalled(in lines: [Line], rooms: Set<String>, message: String, at now: Date) -> CognitiveSubstrate.Sound.Exchange? {
            guard !pairs.isEmpty else { return nil }
            let current = Self.tellingTerms(String(message.prefix(SessionHistoryPromptRenderer.recallQueryCharCap)))
            guard !current.isEmpty else { return nil }
            var previous: [String] = []
            for exchange in directAnswers.reversed() {
                guard let answer = exchange.answer, answer.at <= now,
                      let room = lines[answer.index].conversation, rooms.contains(room) else { continue }
                previous = [answer, exchange.question].flatMap { HistoryPassages.terms(String(lines[$0.index].content.prefix(600))) }
                break
            }
            let terms = current.subtracting(previous)
            guard !terms.isEmpty else { return nil }
            let eligible: [Bool] = pairs.map { pair in
                pair.theirs.at <= now && lines[pair.mine].conversation.map(rooms.contains) == true
            }
            let found = HistoryPassages.best(for: terms.sorted(), in: [(passages, eligible)], parts: false)
            guard let best = found.max(by: { ($0.score, $0.row) < ($1.score, $1.row) }) else { return nil }
            let pair = pairs[best.row]
            let places = Set([lines[pair.question].place, lines[pair.mine].place, lines[pair.theirs.index].place])
            guard places.count == 3, lines.lazy.filter({ places.contains($0.place) }).prefix(4).count == 3 else { return nil }
            return (lines[pair.mine].content, lines[pair.theirs.index].content, pair.theirs.at)
        }
    }
}

extension TurnContext {
    func sound(at now: Date, in session: String, message: String, turn: Turn) -> CognitiveSubstrate.Sound? {
        guard let spec = historyReplaySpec, let history = spec.historySnapshot, !turn.untrustedSteering,
              let author = turn.messageAttribution, author.speaker == .owner, turn.workingHelper == nil,
              turn.origin == nil, turn.steeringStamp().isEmpty, turn.rows.hiddenInput == nil,
              author.relay.contactID == nil, author.relay.via == nil, ["chat", "ios", "telegram"].contains(surface),
              turn.rows.draftRevision == nil, turn.rows.inHand == nil, turn[FramedReply.Held.self] == nil,
              spec.strand?.key != nil || SessionConversation.personLink(session, dataRoot: turn.dataRoot) != nil else { return nil }
        var rooms: Set<String> = [session]
        let scope: String
        if let strand = spec.strand, let key = strand.key {
            rooms.formUnion(strand.conversations)
            scope = "strand:" + key
        } else {
            scope = "session:" + session
        }
        return history.laid.speech.read(history.laid.rendered, rooms: rooms, scope: scope, message: message, at: now, context: fluidContextTurn)
    }
}
