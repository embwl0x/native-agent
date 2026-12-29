import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ContactStory.swift` | One contact's conversation told as a session's story is: each message beside what came of it, whoever began it, newest first, and one of them whole by its cursor; each names its conversation and everyone whose words or steering are in it, and is trusted only when all of them are; a named conversation is read alone |

struct ContactStory {
    let agent: String
    let name: String
    let dataRoot: URL
    let turn: Turn
    var cursor: String?
    var since: Date?
    var limit = 100
    var conversation: AgentConversationRecord?
    var unseen: [AgentConversationExchange] = []
    var besides: [ContactThread.Line] = []

    private struct Moment {
        let key: String
        let at: Date
        var send: String?
        var kept: AgentMessageStanding.Kept?
        var record: Experience?
        var queued: AgentContactFlight.Queued?
        var asked: [ContactThread.Line] = []
        var answers: [ContactThread.Line] = []

        var latest: Date { ([at] + (asked + answers).map(\.at)).max() ?? at }

        func holds(_ id: String) -> Bool { key == id || (asked + answers).contains { $0.id == id } }
    }

    private struct Places {
        private var sends: [String: AgentConversationRecord] = [:]
        private var sessions: [String: [AgentConversationRecord]] = [:]
        private let held: HeldSends

        init(_ records: [AgentConversationRecord], dataRoot: URL) {
            held = HeldSends(dataRoot: dataRoot)
            for row in records {
                for id in (row.exchanges ?? []).map(\.id) + (row.queued ?? []).map(\.id) { sends[id] = row }
                guard row.agent.hasPrefix("peer:") else { continue }
                sessions[ContactThread.session(owner: String(row.agent.dropFirst(5)), conversation: row.conversationID), default: []].append(row)
            }
        }

        func of(_ moment: Moment) -> [AgentConversationRecord] {
            if let row = moment.send.flatMap({ sends[$0] }) { return [row] }
            let rows = (moment.asked + moment.answers).lazy.compactMap(\.session).first.flatMap { sessions[$0] } ?? []
            guard Set(rows.map(\.label)).count > 1, let sent = moment.send.flatMap({ held.read($0).sent }),
                  let row = rows.first(where: { $0.id == sent.row }) else { return rows }
            return [row]
        }

        func name(_ moment: Moment) -> String? {
            let labels = Set(of(moment).map(\.label))
            return labels.count == 1 ? labels.first : nil
        }
    }

    private struct Source {
        let places: Places
        let peers: [AgentPeerContact]
        let members: Set<String>
        let transcript: ContactThread.Transcript
        let known: Set<String>
        let trust: PeerDataTaint.TrustRead
        let ledger: Result<[String: AgentMessageStanding.Kept], Error>

        func trusting(_ sources: [String], dataRoot: URL) -> PeerDataTaint.TrustRead {
            known.isSuperset(of: sources) ? trust : PeerTrust.read(sources, dataRoot: dataRoot, peers: peers)
        }
    }

    func told(_ head: SessionStory.Fields) -> JSONValue {
        var fields = head
        func unavailable(_ detail: String) -> JSONValue {
            guard unseen.isEmpty else {
                fields["exchanges_unavailable"] = .string(detail)
                return .object(fields)
            }
            fields.merge(["status": .string("unavailable"), "detail": .string(detail), "effects": .string("none"),
                          "exchanges": .array([])]) { $1 }
            return .object(fields)
        }
        let peers: [AgentPeerContact]
        do { peers = try AgentPeerStore(dataRoot: dataRoot).list() }
        catch {
            return unavailable("Contact identity could not be read: " + error.localizedDescription
                + ". Repair agents/peers.json; the conversation is preserved.")
        }
        let owner = agent.hasPrefix("peer:") ? String(agent.dropFirst(5)) : agent
        let identity = AgentContactIdentity(contacts: peers)
        let transcript: ContactThread.Transcript
        do { transcript = try ContactThread.mergedTranscript(dataRoot: dataRoot, owner: owner, identity: identity) }
        catch {
            return unavailable(
                "This conversation's session could not be read (\(error.localizedDescription)). The conversation is preserved; no message was repeated.")
        }
        let members = Set(identity.members(agent))
        let history = members.union(identity.transcriptOwners(owner).filter(AgentPeerStore.validID).map { "peer:" + $0 })
        if conversation == nil, cursor == nil, unseen.isEmpty, let session = turn.verifiedSessionID {
            do {
                let sends = try AgentJobStore(dataRoot: dataRoot).jobs().filter {
                    history.contains($0.agent) && $0.messageSession == session && $0.messageID != nil
                }.sorted { $0.startedAt > $1.startedAt }
                if !sends.isEmpty { fields["job_messages"] = .array(sends.prefix(min(limit, 10)).compactMap(\.messageFacts)) }
            } catch { fields["job_messages_unavailable"] = .string(NativeAgentSecretRedactor.redactText(error.localizedDescription)) }
        }
        let records = Result {
            try AgentConversationStore(dataRoot: dataRoot).records(reconcilingApprovals: unseen.isEmpty).filter { history.contains($0.agent) }
        }
        let ledger = records.map(AgentMessageStanding.ledger)
        let lines = thread(transcript, peers: peers)
        let known = Set(lines.flatMap { $0.speakers + $0.steeredBy } + [agent])
        let source = Source(places: Places((try? records.get()) ?? [], dataRoot: dataRoot), peers: peers, members: members, transcript: transcript, known: known,
                            trust: PeerTrust.read(Array(known), dataRoot: dataRoot, peers: peers), ledger: ledger)
        var moments = Self.moments(lines)
        moments += beside(moments, source, members: members)
        if let cursor, let queued = (try? records.get())?.lazy.compactMap({
            members.contains($0.agent) ? AgentContactFlight($0, live: nil)?.queued.first { $0.id == cursor } : nil
        }).first {
            if let index = moments.firstIndex(where: { $0.send == cursor }) { moments[index].queued = queued }
            else { moments.append(Moment(key: cursor, at: queued.at, send: cursor, queued: queued)) }
        }
        if let cursor, !moments.contains(where: { $0.holds(cursor) }) {
            do {
                if let saved = try AgentMessageStanding.recorded(cursor, root: dataRoot), members.contains(saved.agent) {
                    let at = NativeTimestampFormat.parseISO8601FractionalFirst(saved.message.at) ?? .distantPast
                    moments.append(Moment(key: cursor, at: at, send: cursor, record: saved.message))
                }
            } catch { return unavailable(error.localizedDescription) }
        }
        moments = moments.reversed().sorted { $0.at > $1.at }
        if !unseen.isEmpty {
            let ids = Set(unseen.map(\.id))
            if let first = moments.lastIndex(where: { $0.send.map(ids.contains) == true }) { moments = Array(moments[...first]) }
        }
        var unplaced = 0
        if let conversation {
            if case .failure(let error) = records {
                return unavailable("Which messages are in “\(conversation.label)” could not be read: " + error.localizedDescription)
            }
            func here(_ row: AgentConversationRecord) -> Bool {
                row.id == conversation.id || members.contains(row.agent) && row.label == conversation.label
                    && row.conversationID != nil && row.conversationID == conversation.conversationID
            }
            moments = moments.filter { moment in
                let rows = source.places.of(moment)
                guard rows.contains(where: here) else { return false }
                if rows.allSatisfy(here) { return true }
                unplaced += 1
                return false
            }
        }
        if let cursor {
            guard let start = moments.firstIndex(where: { $0.holds(cursor) }) else {
                return unavailable("That exchange was not found in this conversation. The conversation is preserved; no message was repeated.")
            }
            moments = Array(moments[start...])
        }
        if let since {
            let all = moments.count
            moments.removeAll { $0.latest < since }
            if moments.isEmpty, all > 0 {
                fields["detail"] = .string("Nothing was said here since \(NativeTimestampFormat.local(since)). Leave since out to read earlier.")
            }
        }
        let alone = limit == 1
        var page = SessionStory.Page(room: alone ? .open : SessionStory.room(turn, beside: SessionStory.size(fields)), limit: limit)
        var next: String?
        for moment in moments {
            guard page.take(exchange(moment, source, alone: alone)) else { next = moment.key; break }
        }
        let peerWords = page.rows.filter { $0.untrustedRemoteData == true }
        let story = StoryPage(exchanges: page.rows, clipped: page.clipped, nextCursor: next, unplaced: unplaced > 0 ? unplaced : nil,
                              untrustedRemoteData: !peerWords.isEmpty, trusted: peerWords.isEmpty ? nil : peerWords.allSatisfy { $0.trusted == true })
        return .object(fields.merging(story.told) { $1 })
    }

    private func thread(_ transcript: ContactThread.Transcript, peers: [AgentPeerContact]) -> [ContactThread.Line] {
        let lines = besides.isEmpty ? transcript.lines : ContactThread.inOrder(transcript.lines + besides)
        var names = Dictionary(uniqueKeysWithValues: peers.map { ("peer:" + $0.id, $0.name) })
        for line in lines {
            if let source = line.source { names[source] = names[PeerTrust.principal(source, dataRoot: dataRoot, peers: peers)] ?? source }
        }
        return ContactThread.project(lines, person: "the user", names: names, unattested: besides.isEmpty ? nil : name)
    }

    private static func moments(_ lines: [ContactThread.Line]) -> [Moment] {
        var moments: [Moment] = [], sent: [String: Int] = [:], begun: [[String]: Int] = [:]
        for line in lines {
            let run = line.run.map { [line.session ?? "", $0] }
            if let send = line.sendID {
                sent[send] = moments.count
                moments.append(Moment(key: send, at: line.at, send: send, asked: [line]))
            } else if line.mine {
                if let index = run.flatMap({ begun[$0] }) { moments[index].answers.append(line) }
                else { moments.append(Moment(key: line.id, at: line.at, answers: [line])) }
            } else if let index = line.answers.flatMap({ sent[$0] }), moments[index].answers.isEmpty {
                moments[index].answers.append(line)
            } else if let index = run.flatMap({ begun[$0] }) {
                moments[index].asked.append(line)
            } else {
                if let run { begun[run] = moments.count }
                moments.append(Moment(key: line.id, at: line.at, asked: [line]))
            }
        }
        return moments
    }

    private func beside(_ told: [Moment], _ source: Source, members: Set<String>) -> [Moment] {
        let known = Set(told.compactMap(\.send)), fresh = Set(unseen.map(\.id))
        var found = ((try? source.ledger.get()) ?? [:]).compactMap { id, kept -> Moment? in
            guard !known.contains(id),
                  id == cursor || fresh.contains(id) || kept.exchange.phase == "sending" || !agent.hasPrefix("peer:") else { return nil }
            return Moment(key: id, at: kept.exchange.sentAt, send: id, kept: kept)
        }
        guard let cursor, !known.contains(cursor), !found.contains(where: { $0.key == cursor }) else { return found }
        if let sent = HeldSends(dataRoot: dataRoot).read(cursor).sent, sent.contact.map(members.contains) == true {
            found.append(Moment(key: cursor, at: sent.at, send: cursor))
        }
        return found
    }

    private func exchange(_ moment: Moment, _ source: Source, alone: Bool) -> SessionStory.Exchange {
        var told = SessionStory.Exchange()
        told.cursor = moment.key
        told.at = moment.at == .distantPast ? nil : NativeTimestampFormat.fractionalZulu(moment.at)
        told.asked = moment.asked.first.map(Self.words)
        told.by = moment.asked.first?.speaker
        told.trail = .init(asked: moment.asked.dropFirst().map { .init(at: $0.date.map(NativeTimestampFormat.fractionalZulu), words: Self.words($0)) })
        let said = moment.answers.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n\n")
        if moment.asked.isEmpty, moment.send == nil { told.lastSaid = Told(said) }
        else if !said.isEmpty { told.answer = Told(said); told.ended = .answered }
        else { told.ended = .open }
        let lines = moment.asked + moment.answers
        var speakers = lines.flatMap(\.speakers)
        if speakers.isEmpty, lines.contains(where: { line in besides.contains { $0.id == line.id && $0.text == line.text } }) { speakers = [agent] }
        var steering = lines.flatMap(\.steeredBy)
        told.evidence.conversation = source.places.name(moment)
        told.evidence.door = lines.lazy.compactMap(\.door).first
        if let mine = lines.last(where: { $0.role == "assistant" }) {
            told.evidence.basedOn = ConversationReader.basedOn(mine.metadata, dataRoot: dataRoot)
        }
        if let answered = moment.answers.last?.date { told.answered(at: answered, since: moment.at) }
        if let send = moment.send { sent(send, moment, source, alone: alone, into: &told, speakers: &speakers, steering: &steering) }
        let trust = source.trusting(speakers + steering, dataRoot: dataRoot)
        var principals: [String] = []
        for principal in (speakers + steering).map(trust.principal) where principal != "self" && !principals.contains(principal) {
            principals.append(principal)
        }
        guard !principals.isEmpty else { return told }
        let speaker = speakers.isEmpty ? nil : principals[0]
        let others = principals.filter { $0 != speaker || !$0.hasPrefix("peer:") }
        told.evidence.agentID = speaker
        if !others.isEmpty { told.evidence.steeredBy = others }
        told.evidence.untrustedRemoteData = true
        told.evidence.trusted = principals.allSatisfy { trust.ownerTrusts($0) }
        return told
    }

    private func sent(_ send: String, _ moment: Moment, _ source: Source, alone: Bool, into told: inout SessionStory.Exchange,
                      speakers: inout [String], steering: inout [String]) {
        let ledger = try? source.ledger.get()
        let kept = moment.kept ?? ledger?[send]
        let current = kept.flatMap { $0.row.operationID == send ? $0.row : nil }
        let delivered = kept?.row.heldDeliveredAt?[send] != nil || kept?.exchange.status == "delivered"
        let held = moment.answers.isEmpty || alone || moment.asked.isEmpty || delivered ? HeldSends(dataRoot: dataRoot).read(send) : nil
        told.evidence.exchange = send
        let open = moment.answers.isEmpty && !source.transcript.withheldAnswers.contains(nil) && !source.transcript.withheldAnswers.contains(send)
        let contact = kept?.row.agent ?? agent
        if let held, held.answerID(for: contact, row: kept?.row.id) != nil, let answer = held.answered, let text = answer.text {
            if open {
                told.answer = Told(text)
                told.answered(at: answer.at, since: moment.at)
                speakers.append(answer.from ?? agent)
            }
            if open || moment.answers.count == 1 && moment.answers.first?.answers == send
                && moment.answers.first?.speech == AgentContacts.savedReply(owner: String(contact.dropFirst(5)), name: name, text: text).body {
                told.evidence.heldAnswer = send
                if held.delivered != nil { told.evidence.heldAnswerDelivered = true }
            }
        } else if open, let kept, alone || current != nil || !agent.hasPrefix("peer:") || kept.exchange.replyTruncated,
                  let text = current.flatMap({ AgentConversationView.reply($0.sendEvidence) }) ?? kept.exchange.reply {
            told.answer = Told(text)
            if kept.exchange.replyTruncated { told.evidence.answerKeptShort = true }
            if agent.hasPrefix("peer:") { speakers.append(kept.row.agent) }
        }
        if moment.asked.isEmpty {
            asked(send, moment, kept, held, source, into: &told)
            if told.asked != nil { steering += (try? ExperienceStore.at(dataRoot).recordedExperience(send))?.steeredBy ?? [] }
        }
        let standing = stands(send, moment, kept, held, source, answered: told.answer != nil)
        if standing.answer == .refused {
            told.lastSaid = told.answer
            told.answer = nil
        }
        told.ended = held?.passed != nil && told.answer == nil && standing.answer != .stopped ? .passed : Self.ended(standing)
        told.why = standing.why.map { Told($0) }
        told.evidence.standing = standing.word
        told.evidence.deliveredAt = standing.arrivedAt.map(NativeTimestampFormat.fractionalZulu)
        if let current {
            let transport = source.peers.first { "peer:" + $0.id == current.agent }?.transport
            told.evidence.keep(AgentConversationView.sendFacts(current, transport: transport))
            if speakers.isEmpty, current.sendEvidence["untrusted_remote_data"] == .bool(true) { speakers.append(current.agent) }
        }
        guard alone else { return }
        if held?.awaited == true, held?.sent != nil {
            told.evidence.releaseWith = MessageFacts.locator("agent.cancel", ["agent": .string(agent), "exchange": .string(send)])
        }
        guard let row = kept?.row else { return }
        var facts: SessionStory.Fields = [:]
        let here = source.members.contains(row.agent) ? nil : MessageFacts.locator("agent.read", ["agent": .string(agent), "exchange": .string(send)])
        AgentConversationView.addMessageFacts(to: &facts, row: row, id: send, dataRoot: dataRoot, held: held, standing: standing, readWith: here)
        told.evidence.messageFacts = facts["message_facts"]
        told.evidence.readWith = facts["read_with"]
        told.evidence.deliveredAt = facts["delivered_at"]?.stringValue ?? told.evidence.deliveredAt
    }

    private func asked(_ send: String, _ moment: Moment, _ kept: AgentMessageStanding.Kept?, _ held: HeldSend?, _ source: Source,
                       into told: inout SessionStory.Exchange) {
        let withheld = source.transcript.withheldSends.contains(nil) || source.transcript.withheldSends.contains(send)
        let words = moment.queued?.text ?? (withheld ? nil : kept?.exchange.prompt) ?? held.flatMap { HeldSends(dataRoot: dataRoot).asked($0) }
        told.asked = words.map(SessionWords.init(said:))
        told.by = (moment.queued?.byPerson ?? kept?.exchange.byPerson ?? held?.sent?.byPerson) == true ? "the user" : "you"
        if kept?.exchange.promptTruncated == true { told.evidence.askedKeptShort = true }
    }

    private func stands(_ send: String, _ moment: Moment, _ kept: AgentMessageStanding.Kept?, _ held: HeldSend?, _ source: Source,
                          answered: Bool) -> AgentMessageStanding {
        if let queued = moment.queued { return queued.standing(contact: name) }
        if let saved = moment.record { return .recorded(saved, contact: name) }
        if case .failure(let error) = source.ledger, let line = moment.asked.first {
            return .unread(name, answered: answered, fetched: line.fetched, why: error.localizedDescription)
        }
        if let line = moment.asked.first { return .of(send, kept: kept, line: line, contact: name, answered: answered) }
        if let kept { return .of(kept.exchange, in: kept.row, contact: name, answered: answered) }
        return .init(departure: .left, heard: answered, answer: answered ? .came : held?.withdrawn != nil ? .stopped : .none, contact: name)
    }

    private static func ended(_ standing: AgentMessageStanding) -> SessionStory.Ending {
        if standing.answer == .came { return .answered }
        switch standing.departure {
        case .approval: return .waiting
        case .queued, .held, .unclaimed: return .open
        case .going: return .going
        case .stayed: return .failed
        case .unread, .unknown: return .unrecorded
        case .left: break
        }
        switch standing.answer {
        case .came: return .answered
        case .awaited, .none: return .open
        case .unasked: return .unasked
        case .refused, .ended: return .failed
        case .stopped: return .stopped
        case .unknown: return .unrecorded
        }
    }

    private static func words(_ line: ContactThread.Line) -> SessionWords {
        var words = SessionWords(said: line.text)
        let files = line.metadata["attachments"]?.arrayValue?.count ?? 0
        if files > 0 { words.with.append(files == 1 ? "an attached file" : "\(files) attached files") }
        return words
    }
}

private extension SessionStory.Exchange {
    mutating func answered(at date: Date, since: Date) {
        evidence.answeredAt = NativeTimestampFormat.fractionalZulu(date)
        seconds = since == .distantPast || date < since ? nil : date.timeIntervalSince(since)
    }
}

extension ContactStory {
    static func shows(_ send: String, whole told: JSONValue) -> Bool {
        JSONValue.objectArray(told.objectValue?["exchanges"]).contains {
            $0["exchange"] == .string(send) && $0["answer"] != nil && $0["answer_clipped"] == nil
        }
    }

    static func take(_ result: JSONValue, turn: Turn) {
        var ids: [String] = [], timing: [String] = []
        func own(_ send: JSONValue?, _ asked: JSONValue?, _ by: JSONValue?) {
            if let send = send?.stringValue, asked != nil, by == .string("you") { ids.append(send) }
        }
        func collect(_ value: JSONValue) {
            switch value {
            case .object(let fields):
                own(fields["exchange"], fields["asked"] ?? fields["asked_with"], fields["asked_by"])
                if fields["reason"] == .string("conversation_advanced"), fields["exchanges"] == nil {
                    if let time = fields["prior_sent_at"]?.stringValue { timing.append(time) }
                    timing += fields["later_sent_at"]?.arrayValue?.compactMap(\.stringValue) ?? []
                }
                if let sections = fields["sections"]?.arrayValue {
                    var shown: [[JSONValue]: JSONValue] = [:]
                    for section in sections {
                        if let path = section.objectValue?["path"]?.arrayValue { shown[path] = section.objectValue?["value"] }
                    }
                    for (path, value) in shown {
                        if path.last == .string("exchange") {
                            let row = Array(path.dropLast())
                            own(value, shown[row + [.string("asked")]] ?? shown[row + [.string("asked_with"), .int(0)]], shown[row + [.string("asked_by")]])
                        }
                        if path.last == .string("prior_sent_at") || path.dropLast().last == .string("later_sent_at"),
                           let time = value.stringValue { timing.append(time) }
                    }
                }
                if fields["result_handle"] != nil, let content = fields["content"]?.stringValue,
                   let decoded = try? JSONValue.parse(Data(content.utf8)) { collect(decoded) }
                for child in fields.values { collect(child) }
            case .array(let values):
                for child in values { collect(child) }
            default: break
            }
        }
        collect(result)
        if !ids.isEmpty || !timing.isEmpty { turn.seeAgentExchanges(ids, timing: timing) }
    }
}
