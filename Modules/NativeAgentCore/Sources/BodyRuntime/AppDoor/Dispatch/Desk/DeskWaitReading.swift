import DeskCore
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `DeskWaitReading.swift` | Validate the row that can arrive, bind a contact to an open send and recognize a committed answer |

enum DeskWaitReading {
    static let cannotArrive = "I need a time, a known name or id, or words that say what would bring this back."

    static func refusal(_ field: String) -> ToolFailureError {
        ToolFailureError(cannotArrive, argumentPath: "$." + field, effects: .none, owner: "Desk", code: "wait_cannot_arrive")
    }

    static func checked(_ trigger: DeskStep.CausalWait.Trigger, field: String, dataRoot: URL, turn: Turn) async throws -> Trigger {
        try await checked(trigger, field: field, dataRoot: dataRoot, reading: Reading(turn: turn, promise: nil))
    }

    static func checked(_ trigger: Trigger, field: String, dataRoot: URL, reading: Reading) async throws -> Trigger {
        guard case .row(var given) = trigger else { return trigger }
        if given.kind == .message, let who = given.who, who != DeskWaitRow.user,
           OwnerAttentionPolicy.canonicalWaitingOn(who, dataRoot: dataRoot) == "owner",
           let user = DeskWaitRow(kind: .message, who: DeskWaitRow.user, about: given.about) {
            given = user
        }
        func refused(_ words: String, _ key: String = "about") -> ToolFailureError {
            ToolFailureError(words, argumentPath: "$." + field + ".row." + key, effects: .none, code: "invalid_input")
        }
        if let binding = given.binding {
            switch binding.kind {
            case .reply where binding.value == "this": throw refused("Give the message id or about:words from the question.")
            case .about, .reply: if given.userMessage { return .row(given) }
            case .card: throw refused("For a card use kind answer and the card id in about.")
            case .conversation: break
            }
        }
        if given.person != nil || given.letter != nil { return .row(try fromPerson(given, field: field, dataRoot: dataRoot, refused: refused)) }
        var row = given
        if let about = given.about, [.message, .result].contains(given.kind), let sent = try await Self.sent(about, dataRoot: dataRoot) {
            guard sent.open else {
                throw reading.ended(refused("My message \(sent.id) has ended, so read it with "
                    + HeldSends.readCall(sent.id, agent: sent.to) + "."))
            }
            if let who = given.who {
                guard let named = try contact(who, dataRoot: dataRoot, field: field + ".row.who"),
                      try AgentContactIdentity(dataRoot: dataRoot).members(sent.to).contains(where: { $0.caseInsensitiveCompare(named) == .orderedSame }) else {
                    throw refused("My message \(sent.id) went to \(sent.to), so name that contact or leave who out.", "who")
                }
            }
            guard let bound = DeskWaitRow(answerTo: sent.id, from: sent.to) else { throw refusal(field) }
            return .row(bound)
        }
        if let about = given.about {
            let known: String?
            switch given.kind {
            case .act:
                known = try AppActions.action(about, dataRoot: dataRoot, turn: reading.turn)?.id
                if known == nil { throw refused("I need the exact id of an action I can take.") }
            case .answer:
                var found: Experience?
                for id in try names(given, dataRoot: dataRoot).sorted() where found == nil {
                    found = try await experience(id, dataRoot: dataRoot)
                }
                guard let card = found, let decision = card.owes["decide"] else {
                    throw refused("I need the exact id of an open card.")
                }
                guard !decision.phase.isSettled else {
                    throw reading.ended(refused("Card \(about) is already closed."))
                }
                known = card.id
            case .message:
                known = try isDoor(about) || conversation(about, dataRoot: dataRoot) != nil
                    || SessionConversation.checkedRow(bare(about), dataRoot: dataRoot) != nil ? about : nil
                if known == nil {
                    if given.who == nil, let who = try contact(about, dataRoot: dataRoot, field: field + ".row.about"),
                       let from = DeskWaitRow(kind: .message, who: who) {
                        return .row(try await answering(from, dataRoot: dataRoot, reading: reading))
                    }
                    guard !looksLikeID(about), let subject = subject(about) else {
                        throw refused("I need a known conversation or message id, or a subject in words.")
                    }
                    let who = given.who ?? DeskWaitRow.user
                    guard let message = DeskWaitRow(kind: .message, who: who, about: subject) else { throw refusal(field) }
                    row = message
                }
            case .result:
                if let job = try job(about, dataRoot: dataRoot, asking: reading.turn) {
                    guard !job.state.isTerminal else {
                        throw reading.ended(refused("That job has ended, so read it with agent.read {job:\"\(job.id)\"}."))
                    }
                    if let who = given.who,
                       try !matches(who, job: job, dataRoot: dataRoot, field: field) {
                        throw refused("That contact doesn’t match this job, so check who or give the job id alone.", "who")
                    }
                    guard let bound = DeskWaitRow(kind: .result, about: job.id) else { throw refusal(field) }
                    return .row(bound)
                }
                known = try returns(about, dataRoot: dataRoot) ? about : nil
                if known == nil {
                    throw refused("I need the exact id of a job, helper or conversation.")
                }
            case .arrival: known = about
            }
            if let known {
                guard let named = DeskWaitRow(kind: given.kind, who: given.who, about: known) else { throw refusal(field) }
                row = named
            }
        }
        guard let who = row.who, ![DeskWaitRow.user, DeskWaitRow.agent].contains(who) else {
            guard row.who == nil else { return .row(row) }
            return .row(try await answering(row, dataRoot: dataRoot, reading: reading))
        }
        if who.hasPrefix("bot:") {
            guard try helper(String(who.dropFirst(4)), dataRoot: dataRoot) else {
                throw refused("I need the exact id of a private helper.", "who")
            }
            return .row(row)
        }
        guard let contact = try contact(who, dataRoot: dataRoot, field: field + ".row.who"), let named = DeskWaitRow(kind: row.kind, who: contact, about: row.about) else {
            throw ToolFailureError("I need one contact from agent.contacts, a mail address or a phone number for \(who).",
                argumentPath: "$." + field + ".row.who", effects: .none, code: "invalid_input")
        }
        return .row(try await answering(named, dataRoot: dataRoot, reading: reading))
    }

    private static func fromPerson(_ given: DeskWaitRow, field: String, dataRoot: URL,
                                   refused: (String, String) -> ToolFailureError) throws -> DeskWaitRow {
        let number = given.person?.hasPrefix("+") == true
        let sources: [GrantedSenses.Source] = given.letter?.contains("@") == true ? [.mail] : number || given.letter != nil ? [.messages] : [.mail, .messages]
        guard sources.contains(where: { GrantedSenses.gate(.init(source: $0), dataRoot: dataRoot) != .off }) else {
            let names = sources.map(\.name).joined(separator: " and ")
            throw refused("I need Read for \(names) in Trust to hear their reply.", "who")
        }
        if let about = given.about, given.letter == nil {
            guard UUID(uuidString: about) != nil else {
                throw refused("Give the id of my letter in about, or leave it out for their next one.", "about")
            }
        }
        guard let row = DeskWaitRow(kind: .message, who: given.person, about: given.letter) else { throw refusal(field) }
        return row
    }

    static func experience(_ id: String, dataRoot: URL) async throws -> Experience? {
        let store = ExperienceStore.at(dataRoot)
        await store.drained()
        return try await store.experience(id)
    }

    static func sent(_ about: String, dataRoot: URL) async throws -> (id: String, to: String, open: Bool)? {
        let id = (about.hasPrefix("send:") ? String(about.dropFirst(5)) : about).lowercased()
        guard UUID(uuidString: id) != nil, let experience = try await experience(id, dataRoot: dataRoot), experience.kind == .message,
              let answer = experience.owes["answer"], answer.to.hasPrefix("agent:") else { return nil }
        return (id, String(answer.to.dropFirst(6)), !answer.phase.isSettled)
    }

    private static func answering(_ row: DeskWaitRow, dataRoot: URL, reading: Reading) async throws -> DeskWaitRow {
        guard [.message, .result].contains(row.kind), row.send == nil, let scope = reading.promise?.sessionId ?? reading.turn.verifiedSessionID ?? reading.turn.session else { return row }
        return try await answering(row, dataRoot: dataRoot, scope: scope, at: reading.promise?.repliedAt ?? reading.promise?.occurredAt)
    }

    static func answering(_ row: DeskWaitRow, dataRoot: URL, scope: String, at promised: Date? = nil) async throws -> DeskWaitRow {
        let records = try AgentConversationStore(dataRoot: dataRoot).records()
        let place = row.about.flatMap { isDoor($0) ? nil : AgentConversationStore.conversation(bare($0), scope: nil, in: records) }
        guard row.about == nil || place != nil, let agent = row.who ?? place?.agent, agent.hasPrefix("peer:") else { return row }
        let members = try AgentContactIdentity(dataRoot: dataRoot).members(agent)
        var asked: [(id: String, at: Date, settled: Date?)] = []
        for record in records where members.contains(record.agent) && (place == nil || place?.id == record.id) {
            for exchange in record.exchanges ?? [] where (exchange.scopeSessionID ?? record.scopeSessionID) == scope
                && exchange.byPerson != true && exchange.expectsReply != false { asked.append((exchange.id, exchange.sentAt, exchange.settledAt)) }
            for item in record.queued ?? [] where (item.scopeSessionID ?? record.scopeSessionID) == scope && item.byPerson != true {
                asked.append((item.id, item.queuedAt, nil))
            }
        }
        for one in asked.sorted(by: { $0.at > $1.at }) {
            if let promised, one.at > promised { continue }
            if let sent = try await Self.sent(one.id, dataRoot: dataRoot),
               sent.open || promised.map({ at in one.settled.map { $0 > at } == true }) == true {
                return DeskWaitRow(answerTo: sent.id, from: sent.to) ?? row
            }
        }
        return row
    }

    static func waitedSends(dataRoot: URL) async throws -> Set<String> {
        let items = try await DeskStore(dataRoot: dataRoot).liveState().items.filter { !$0.status.isTerminal }
        return Set(items.flatMap { item in
            var sends = item.blockedOn.filter { $0.hasPrefix("exp:") }.map { String($0.dropFirst(4)) }
            sends += item.step?.causalWait?.trigger.rows.compactMap(\.send) ?? []
            return sends
        })
    }

    static func names(_ row: DeskWaitRow, dataRoot: URL) throws -> Set<String> {
        if row.subject != nil { return [] }
        if let binding = row.binding, binding.kind != .conversation {
            if binding.kind == .reply { return [binding.value, NativeAgentEngine.phoneMessageID(binding.value)] }
            return [binding.value]
        }
        guard let about = row.about, row.person == nil, row.letter == nil else { return [] }
        switch row.kind {
        case .act: return [about, ToolNameAliases.actionKey(about)]
        case .answer:
            let card = bare(about)
            return [card, "interaction:" + card]
        case .arrival: return [about]
        case .message, .result:
            let id = bare(about)
            guard !isDoor(id), let row = try conversation(id, dataRoot: dataRoot) else { return [about, id] }
            let thread = row.agent.hasPrefix("peer:")
                ? ContactThread.session(owner: String(row.agent.dropFirst(5)), conversation: row.conversationID) : row.conversationID
            return Set([about, id, row.id, thread].compactMap { $0 })
        }
    }

    private static func matches(_ who: String, job: AgentJob, dataRoot: URL, field: String? = nil) throws -> Bool {
        if job.isOwn { return [AgentJob.own, DeskWaitRow.agent].contains(who) }
        let name: String
        if let field {
            guard let found = try contact(who, dataRoot: dataRoot, field: field + ".row.who") else { return false }
            name = found
        } else { name = who }
        return try AgentPeerStore(dataRoot: dataRoot).contacts(named: name).map(\.id) == [job.contact]
    }

    private static func jobID(_ row: DeskWaitRow) -> String? {
        guard row.kind == .result, let id = row.about.map(work), AgentJob.isID(id) else { return nil }
        return id
    }

    static func searched(_ row: DeskWaitRow) -> String? {
        if let person = row.person, person.contains("@") { return person }
        return switch row.kind {
        case .act: row.about.map(ToolNameAliases.actionKey)
        case .answer: row.about.map(bare)
        case .result: jobID(row)
        case .message, .arrival: nil
        }
    }

    static func came(_ row: DeskWaitRow, in experience: Experience, since: Date, afterRow: Int64?, dataRoot: URL) async throws -> Arrival? {
        if row.send != nil {
            guard row.matches(experience, named: []), let answer = experience.owes["answer"] else { return nil }
            return answer.phase == .accepted ? .came : .closed(unanswered(answer.reason))
        }
        if let id = jobID(row) {
            guard let news = experience.happening, let state = AgentJob.returnedEnding(news, of: id),
                  DeskClock.parseISO(experience.at).map({ $0 > since }) == true else { return nil }
            if let who = row.who {
                guard let job = try job(id, dataRoot: dataRoot), try matches(who, job: job, dataRoot: dataRoot) else { return nil }
            }
            return .job(id, state)
        }
        guard row.rows.contains(experience.kind), experience.happening.map(AgentConversationStore.carriesNoReply) != true else { return nil }
        if row.kind != .answer {
            guard let at = DeskClock.parseISO(experience.at), at >= since else { return nil }
            if at == since {
                guard let afterRow, try ExperienceStore.at(dataRoot).heardPosition(experience.id).row > afterRow else { return nil }
            }
        }
        var named = try names(row, dataRoot: dataRoot)
        if let binding = row.binding, binding.kind == .reply, binding.value.hasPrefix("answer:"),
           experience.attribution?.speaker == .owner, experience.evidence.contains(where: { $0.source == DeskWaitRow.answering }),
           let answer = try await ExperienceStore.at(dataRoot).experience(binding.value), answer.kind == .answer {
            for ref in answer.evidence where ref.source.hasPrefix(Matter.conversations) {
                named.insert(ref.id)
                named.insert(NativeAgentEngine.phoneMessageID(ref.id))
            }
        }
        if !row.matches(experience, named: named) {
            guard row.hearsWords, let who = row.who, who.hasPrefix("peer:"),
                  case .peer(let id)? = experience.attribution?.speaker, who != "peer:" + id,
                  try AgentContactIdentity(dataRoot: dataRoot).members(who).contains("peer:" + id),
                  let door = DeskWaitRow(kind: .message, who: "peer:" + id, about: row.about),
                  door.matches(experience, named: named) else { return nil }
        }
        guard row.kind == .answer else { return .came }
        let byUser = DeskWaitRow.answeredByUser(experience)
        guard byUser || row.about != nil else { return nil }
        let history = try await ExperienceStore.at(dataRoot).recordedExperiences(.init(id: experience.id), history: true).history
        let settled = history?.objectValue?["owes"]?.objectValue?["decide"]?.arrayValue?.first {
            $0.objectValue?["phase"]?.stringValue.flatMap(ObligationPhase.init(rawValue:))?.isSettled == true
        }
        guard let at = settled?.objectValue?["at"]?.stringValue.flatMap(DeskClock.parseISO), at > since else { return nil }
        return byUser ? .came : .closed("The card you waited on closed without the user's answer")
    }

    enum Arrival { case came, closed(String), job(String, AgentJob.State) }

    private static func unanswered(_ reason: ObligationPhase.LetGo?) -> String {
        switch reason {
        case .cancelled: "The message you waited on was cancelled before an answer came"
        case .replaced: "A later message took the place of the one you waited on, so its answer is no longer awaited"
        case .abandoned: "The agent you waited on is gone: its session ended, or it is no longer a contact, and it had not answered"
        case .failed: "The message you waited on failed and no answer will come"
        case .expired, .read, .answered, .retired, nil: "The message you waited on was let go without an answer"
        }
    }

    private static func bare(_ id: String) -> String {
        for prefix in ["approval:", "interaction:", "conversation:"] where id.hasPrefix(prefix) { return String(id.dropFirst(prefix.count)) }
        return id
    }

    private static func isDoor(_ id: String) -> Bool { MyQueue.Door(rawValue: id) != nil }

    private static func helper(_ id: String, dataRoot: URL) throws -> Bool {
        guard let id = UUID(uuidString: id) else { return false }
        let read = try BotDefinitionStore(dataRoot: dataRoot).read()
        return read.unread.contains(id) || read.definitions.contains { $0.id == id && $0.deleted != true }
    }

    private static func returns(_ about: String, dataRoot: URL) throws -> Bool {
        if about.hasPrefix("phone:request:") || about.hasPrefix("wake:") { return true }
        let id = work(about)
        return try helper(id, dataRoot: dataRoot) || conversation(id, dataRoot: dataRoot) != nil
    }

    private static func work(_ about: String) -> String {
        about.hasPrefix("job:") || about.hasPrefix("bot:") ? String(about.dropFirst(4)) : bare(about)
    }

    private static func job(_ about: String, dataRoot: URL, asking turn: Turn? = nil) throws -> AgentJob? {
        let id = work(about)
        let jobs = try AgentJobStore(dataRoot: dataRoot).jobs()
        if id.hasPrefix("job-"), AgentJob.shortName(id) == id {
            let here = turn.flatMap { AgentScreen.WorkAudience.limits($0, scope: $0.verifiedSessionID, root: dataRoot) ? $0 : nil }
            let matches = jobs.filter { job in
                AgentJob.shortName(job.id) == id && here.map { $0.verifiedSessionID != nil && $0.verifiedSessionID == job.commission.session } != false
            }
            return matches.count == 1 ? matches.first : nil
        }
        return jobs.first { $0.id == id }
    }

    private static func conversation(_ id: String, dataRoot: URL) throws -> AgentConversationRecord? {
        AgentConversationStore.conversation(bare(id), scope: nil, in: try AgentConversationStore(dataRoot: dataRoot).records())
    }

    static func commission(who: String?, name: String? = nil, dataRoot: URL, reading: Reading) throws -> Trigger? {
        let since = reading.promise?.repliedAt ?? reading.promise?.occurredAt
        let session = reading.promise?.sessionId ?? reading.turn.verifiedSessionID
        let turn = reading.promise?.turnId ?? reading.turn.id
        let contacts = try AgentContactIdentity(dataRoot: dataRoot)
        let members = who.map(contacts.members) ?? []
        let jobs = try AgentJobStore(dataRoot: dataRoot).jobs().filter { job in
            guard session != nil && job.commission.session == session || job.commission.turn == turn else { return false }
            if let since {
                guard job.startedAt <= since, job.endedAt.map({ $0 > since }) ?? !job.state.isTerminal else { return false }
            } else if job.state.isTerminal { return false }
            guard let who else { return name.map { job.name.caseInsensitiveCompare($0) == .orderedSame } == true }
            if let helper = job.helper { return who.lowercased() == "bot:" + helper.id.uuidString.lowercased() }
            return members.contains(job.agent)
        }
        let here = jobs.filter { $0.commission.turn == turn }
        let relevant = here.isEmpty ? jobs : here
        if relevant.count == 1, let job = relevant.first, let row = DeskWaitRow(kind: .result, about: job.id) {
            if job.state.isTerminal { throw AlreadyArrived() }
            return .row(row)
        }
        return nil
    }

    static func message(_ who: String, topic: String?, field: String, dataRoot: URL, reading: Reading) async throws -> Trigger {
        if topic == nil, let job = try commission(who: who, dataRoot: dataRoot, reading: reading) {
            return job
        }
        guard let row = DeskWaitRow(kind: .message, who: who, about: topic) else { throw refusal(field) }
        if topic != nil { return .row(row) }
        return .row(try await answering(row, dataRoot: dataRoot, reading: reading))
    }

    static func named(_ text: String, dataRoot: URL, reading: Reading, field: String) async throws -> DeskStep.CausalWait.Trigger? {
        if Happening.Letter.address(text) != nil, let row = DeskWaitRow(kind: .message, who: text) {
            return try await checked(.row(row), field: field, dataRoot: dataRoot, reading: reading)
        }
        if let contact = try contact(text, dataRoot: dataRoot) {
            return try await message(contact, topic: nil, field: field, dataRoot: dataRoot, reading: reading)
        }
        switch try AgentConversationStore(dataRoot: dataRoot).resolveConversation(text) {
        case .agent(let row)?:
            guard let wait = DeskWaitRow(kind: .message, about: row.id) else { return nil }
            return .row(try await answering(wait, dataRoot: dataRoot, reading: reading))
        case .session?: return DeskWaitRow(kind: .message, about: text).map { .row($0) }
        case nil: return nil
        }
    }

    static func speakerName(_ row: DeskWaitRow, dataRoot: URL) throws -> String? {
        if row.kind == .result, let about = row.about, let job = try job(about, dataRoot: dataRoot) {
            return try job.helper?.name ?? AgentContactIdentity(dataRoot: dataRoot).peerNames[job.agent] ?? job.name
        }
        guard let who = row.who else { return nil }
        guard who.hasPrefix("bot:") else { return try AgentContactIdentity(dataRoot: dataRoot).peerNames[who] }
        return try BotDefinitionStore(dataRoot: dataRoot).list().first {
            ("bot:" + $0.id.uuidString).caseInsensitiveCompare(who) == .orderedSame
        }?.name
    }

    enum Handoff {
        case contact, unmatched, unreadable

        init(_ name: String, dataRoot: URL) {
            do { self = try DeskWaitReading.contact(name, dataRoot: dataRoot) == nil ? .unmatched : .contact }
            catch { self = .unreadable }
        }

        var issue: String? {
            switch self {
            case .contact: nil
            case .unmatched: "This can't come back on its own."
            case .unreadable: "I can't check my contacts."
            }
        }
    }

    static func waitingForReply(_ item: DeskItem, dataRoot: URL) -> String? {
        guard !item.status.isTerminal, !item.isStopped else { return nil }
        let rows = item.step?.causalWait?.trigger.rows ?? []
        let sends = rows.compactMap(\.send) + item.blockedOn.filter { $0.hasPrefix("exp:") }.map { String($0.dropFirst(4)) }
        var words: [String] = []
        func add(_ standing: AgentMessageStanding) {
            let line = standing.contact + " · " + standing.datedWord
            if !words.contains(line) { words.append(line) }
        }
        do {
            for send in sends where UUID(uuidString: send) != nil {
                if let found = try AgentMessageStanding.find(message: nil, exchange: send, root: dataRoot) { add(found.standing) }
            }
            for id in rows.compactMap(jobID) {
                if let standing = try job(id, dataRoot: dataRoot)?.messageStanding { add(standing) }
            }
        } catch { words.append("I couldn’t read the receipt.") }
        return words.isEmpty ? nil : words.joined(separator: " · ")
    }

    static func waitIssue(_ item: DeskItem, dataRoot: URL) -> String? {
        if let receipt = waitingForReply(item, dataRoot: dataRoot) { return receipt }
        guard !item.isStopped, case .other(let name, _)? = DeskNextMove.party(item, dataRoot: dataRoot) else { return nil }
        return Handoff(name, dataRoot: dataRoot).issue
    }

    static func handoff(_ root: URL) -> (String) -> String {
        { name in
            switch Handoff(name, dataRoot: root) {
            case .contact: "when handed back from " + name
            case .unmatched: "no automatic return"
            case .unreadable: "contacts unreadable"
            }
        }
    }

    private static func contact(_ name: String, dataRoot: URL, field: String = "on") throws -> String? {
        try AgentPeerStore(dataRoot: dataRoot).readingContact(name, field: "$." + field)
    }
}
