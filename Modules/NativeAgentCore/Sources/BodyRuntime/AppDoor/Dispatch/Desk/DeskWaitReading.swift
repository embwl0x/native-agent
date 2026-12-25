import DeskCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `DeskWaitReading.swift` | `DeskWaitReading`: what the agent says work waits for, read into one row that can arrive, or refused with the two honest moves, a wait on a contact bound to the newest open message of mine it is to answer, a wait on a person's letter or text by their address or number, and the one reading of whether a committed row is it |

enum DeskWaitReading {
    static let cannotArrive = """
        Nothing in the record can bring this back, so it would wait forever. Say the row that would: \
        \(DeskWaitRow.forms), \
        {desk:<id>} or {at:<ISO time>}. \
        If only a person knows, ask them: desk.wait with on:"owner" and the question in note. If it is not worth asking, let it go: \
        desk.close with canceled true and the reason.
        """

    static func refusal(_ field: String) -> ToolFailureError {
        ToolFailureError(cannotArrive, argumentPath: "$." + field, effects: .none, owner: "Desk", code: "wait_cannot_arrive")
    }

    static func checked(_ trigger: DeskStep.CausalWait.Trigger, field: String, dataRoot: URL, turn: Turn?) async throws -> DeskStep.CausalWait.Trigger {
        guard case .row(let given) = trigger else { return trigger }
        func refused(_ words: String, _ key: String = "about") -> ToolFailureError {
            ToolFailureError(words, argumentPath: "$." + field + ".row." + key, effects: .none, code: "invalid_input")
        }
        if given.person != nil || given.letter != nil { return .row(try fromPerson(given, field: field, dataRoot: dataRoot, refused: refused)) }
        var row = given
        if let about = given.about, [.message, .result].contains(given.kind), let sent = try await Self.sent(about, dataRoot: dataRoot) {
            guard sent.open else {
                throw refused("My message \(sent.id) already has its ending, so nothing more would come back on it. Read it with "
                    + HeldSends.readCall(sent.id, agent: sent.to) + ".")
            }
            if let who = given.who {
                let named = Set(try AgentPeerStore(dataRoot: dataRoot).references(named: who).map { $0.lowercased() })
                guard try !named.isDisjoint(with: AgentContactIdentity(dataRoot: dataRoot).members(sent.to).map { $0.lowercased() }) else {
                    throw refused("My message \(sent.id) went to \(sent.to), not to \(who), so \(who) would never answer it. "
                        + "Name that contact, or leave who out.", "who")
                }
            }
            guard let bound = DeskWaitRow(answerTo: sent.id, from: sent.to) else { throw refusal(field) }
            return .row(bound)
        }
        if let about = given.about {
            let known: String?
            switch given.kind {
            case .act:
                known = try AppActions.action(about, dataRoot: dataRoot, turn: turn)?.id
                if known == nil { throw refused("No action of mine is called \(about), so that act would never come. Name its exact id.") }
            case .answer:
                var found: Experience?
                for id in try names(given, dataRoot: dataRoot).sorted() where found == nil {
                    found = try await experience(id, dataRoot: dataRoot)
                }
                guard let card = found, let decision = card.owes["decide"] else {
                    throw refused("No card is called \(about), so its answer would never come. Name the card's exact id.")
                }
                guard !decision.phase.isSettled else {
                    throw refused("Card \(about) is already closed, so no answer to it is still to come. Read it instead.")
                }
                known = card.id
            case .message:
                known = try isDoor(about) || conversation(about, dataRoot: dataRoot) != nil
                    || SessionConversation.checkedRow(bare(about), dataRoot: dataRoot) != nil ? about : nil
                if known == nil { throw refused("No conversation or door is called \(about), so no message would come there. Name its exact id.") }
            case .result:
                if let job = try job(about, dataRoot: dataRoot) {
                    guard !job.state.isTerminal else {
                        throw refused("That work already ended. \(job.ended) Read it with agent.read {job:\"\(job.id)\"}.")
                    }
                    if let who = given.who, try !matches(who, job: job, dataRoot: dataRoot) {
                        throw refused("That contact doesn’t match this job. Check who or give the job ID alone.", "who")
                    }
                    guard let bound = DeskWaitRow(kind: .result, about: job.id) else { throw refusal(field) }
                    return .row(bound)
                }
                known = try returns(about, dataRoot: dataRoot) ? about : nil
                if known == nil {
                    throw refused("No job, helper or conversation is called \(about), so nothing would come back on it. Name its exact id.")
                }
            case .arrival: known = about
            }
            guard let named = DeskWaitRow(kind: given.kind, who: given.who, about: known) else { throw refusal(field) }
            row = named
        }
        guard let who = row.who, ![DeskWaitRow.user, DeskWaitRow.agent].contains(who) else {
            guard row.who == nil else { return .row(row) }
            return .row(try await answering(row, dataRoot: dataRoot, turn: turn))
        }
        if who.hasPrefix("bot:") {
            guard try helper(String(who.dropFirst(4)), dataRoot: dataRoot) else {
                throw refused("No private helper is called \(who). Name its exact id.", "who")
            }
            return .row(row)
        }
        guard let contact = try contact(who, dataRoot: dataRoot), let named = DeskWaitRow(kind: row.kind, who: contact, about: row.about) else {
            throw ToolFailureError("No one contact is called \(who). Choose the exact contact from agent.contacts. "
                + "If it is a person, name their mail address or phone number, so their next letter or text is it.",
                argumentPath: "$." + field + ".row.who", effects: .none, code: "invalid_input")
        }
        return .row(try await answering(named, dataRoot: dataRoot, turn: turn))
    }

    private static func fromPerson(_ given: DeskWaitRow, field: String, dataRoot: URL,
                                   refused: (String, String) -> ToolFailureError) throws -> DeskWaitRow {
        let number = given.person?.hasPrefix("+") == true
        let sources: [GrantedSenses.Source] = given.letter?.contains("@") == true ? [.mail] : number || given.letter != nil ? [.messages] : [.mail, .messages]
        guard sources.contains(where: { GrantedSenses.gate(.init(source: $0), dataRoot: dataRoot) != .off }) else {
            let names = sources.map(\.name).joined(separator: " and ")
            throw refused("I can't read \(names) on this Mac, so nothing they send there would reach me. "
                + "Ask the user to turn on Read for \(names) in Trust, or to tell me when it comes: on:\"owner\".", "who")
        }
        if let about = given.about, given.letter == nil {
            guard UUID(uuidString: about) != nil else {
                throw refused("From a person, about is the id of my letter they answer, or left out for their next one. "
                    + "\(about) is no letter of mine.", "about")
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

    private static func sent(_ about: String, dataRoot: URL) async throws -> (id: String, to: String, open: Bool)? {
        let id = (about.hasPrefix("send:") ? String(about.dropFirst(5)) : about).lowercased()
        guard UUID(uuidString: id) != nil, let experience = try await experience(id, dataRoot: dataRoot), experience.kind == .message,
              let answer = experience.owes["answer"], answer.to.hasPrefix("agent:") else { return nil }
        return (id, String(answer.to.dropFirst(6)), !answer.phase.isSettled)
    }

    private static func answering(_ row: DeskWaitRow, dataRoot: URL, turn: Turn?) async throws -> DeskWaitRow {
        guard [.message, .result].contains(row.kind), row.send == nil, let scope = turn?.verifiedSessionID ?? turn?.session else { return row }
        let records = try AgentConversationStore(dataRoot: dataRoot).records()
        let place = row.about.flatMap { isDoor($0) ? nil : AgentConversationStore.conversation(bare($0), scope: nil, in: records) }
        guard row.about == nil || place != nil, let agent = row.who ?? place?.agent, agent.hasPrefix("peer:") else { return row }
        let members = try AgentContactIdentity(dataRoot: dataRoot).members(agent)
        var asked: [(id: String, at: Date)] = []
        for record in records where members.contains(record.agent) && (place == nil || place?.id == record.id) {
            for exchange in record.exchanges ?? [] where (exchange.scopeSessionID ?? record.scopeSessionID) == scope
                && exchange.byPerson != true && exchange.expectsReply != false { asked.append((exchange.id, exchange.sentAt)) }
            for item in record.queued ?? [] where (item.scopeSessionID ?? record.scopeSessionID) == scope && item.byPerson != true {
                asked.append((item.id, item.queuedAt))
            }
        }
        for one in asked.sorted(by: { $0.at > $1.at }) {
            if let sent = try await Self.sent(one.id, dataRoot: dataRoot), sent.open { return DeskWaitRow(answerTo: sent.id, from: sent.to) ?? row }
        }
        return row
    }

    static func waitedSends(dataRoot: URL) async throws -> Set<String> {
        let items = try await DeskStore(dataRoot: dataRoot).liveState().items.filter { !$0.status.isTerminal }
        return Set(items.flatMap { item in
            var sends = item.blockedOn.filter { $0.hasPrefix("exp:") }.map { String($0.dropFirst(4)) }
            if case .row(let row)? = item.step?.causalWait?.trigger, let send = row.send { sends.append(send) }
            return sends
        })
    }

    static func names(_ row: DeskWaitRow, dataRoot: URL) throws -> Set<String> {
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

    private static func matches(_ who: String, job: AgentJob, dataRoot: URL) throws -> Bool {
        if job.isOwn { return [AgentJob.own, DeskWaitRow.agent].contains(who) }
        return try AgentPeerStore(dataRoot: dataRoot).contacts(named: who).map(\.id) == [job.contact]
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

    static func came(_ row: DeskWaitRow, in experience: Experience, since: Date, dataRoot: URL) async throws -> Arrival? {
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
        guard row.rows.contains(experience.kind), experience.happening.map(AgentConversationStore.carriesNoReply) != true,
              row.matches(experience, named: try names(row, dataRoot: dataRoot)) else { return nil }
        guard row.kind == .answer else { return DeskClock.parseISO(experience.at).map { $0 > since } == true ? .came : nil }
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

    private static func job(_ about: String, dataRoot: URL) throws -> AgentJob? {
        let id = work(about)
        return try AgentJobStore(dataRoot: dataRoot).jobs().first { $0.id == id }
    }

    private static func conversation(_ id: String, dataRoot: URL) throws -> AgentConversationRecord? {
        AgentConversationStore.conversation(bare(id), scope: nil, in: try AgentConversationStore(dataRoot: dataRoot).records())
    }

    static func named(_ text: String, dataRoot: URL, turn: Turn?) async throws -> DeskStep.CausalWait.Trigger? {
        if let when = MyQueue.When(text) {
            if case .at(let date) = when { return .at(date) }
            if let row = when.row { return try await checked(.row(row), field: "on", dataRoot: dataRoot, turn: turn) }
        }
        if Happening.Letter.address(text) != nil, let row = DeskWaitRow(kind: .message, who: text) {
            return try await checked(.row(row), field: "on", dataRoot: dataRoot, turn: turn)
        }
        if let contact = try contact(text, dataRoot: dataRoot), let row = DeskWaitRow(kind: .message, who: contact) {
            return .row(try await answering(row, dataRoot: dataRoot, turn: turn))
        }
        switch try AgentConversationStore(dataRoot: dataRoot).resolveConversation(text) {
        case .agent(let row)?:
            guard let wait = DeskWaitRow(kind: .message, about: row.id) else { return nil }
            return .row(try await answering(wait, dataRoot: dataRoot, turn: turn))
        case .session?: return DeskWaitRow(kind: .message, about: text).map { .row($0) }
        case nil: return nil
        }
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

    static func waitIssue(_ item: DeskItem, dataRoot: URL) -> String? {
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

    private static func contact(_ name: String, dataRoot: URL) throws -> String? {
        let found = try AgentPeerStore(dataRoot: dataRoot).references(named: name)
        return found.count == 1 ? found.first : nil
    }
}
