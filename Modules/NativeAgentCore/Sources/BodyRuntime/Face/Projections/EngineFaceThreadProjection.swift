import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `EngineFaceThreadProjection.swift` | Finished contact rooms, the stretches of one a window asks for with how many messages stand before each, each message with the views shown in it and each of ours with its standing, a room that cannot be read saying so alone, helper history and record-bound Stop/resend commands |

enum EngineFaceThreadProjection {
    struct Input: Sendable {
        var id: String
        var contact: AgentContactPresentation?
        var helper: BotsShelfRecord?
        var agentName: String
        var lines: [AgentContactThreadLine]
        var flight: AgentContactFlight?
        var waiting: Bool
        var sessions: [String]
        var state: FaceReadState
        var isWhole = true
    }

    @MainActor static func input(_ id: String, engine: NativeAgentEngine) -> Input {
        let owner = engine.contactThreads
        _ = owner.partial(for: id)
        let helperID = id.hasPrefix("bot:") ? UUID(uuidString: String(id.dropFirst(4))) : nil
        let helper = helperID.flatMap { id in owner.helpers.first { $0.id == id } }
        let contact = owner.contacts.first { $0.id == id }
        let loaded = owner.loaded && (!id.hasPrefix("bot:") || owner.helpersLoaded)
        let issue = owner.contactRefreshError ?? owner.issue(for: id) ?? (id.hasPrefix("bot:") ? owner.helpersRefreshError : nil)
        let state: FaceReadState
        if let issue { state = .unavailable(failure("contact_history_unavailable", issue)) }
        else if !loaded || !owner.isRead(id) { state = .waiting(on: "contact history") }
        else if contact == nil && helper == nil {
            state = .unavailable(failure("contact_not_found", "This contact is absent from the checked directory. Its saved history is kept."))
        } else if let issue = engine.transcripts.sessionIndexError {
            state = .unavailable(failure("contact_sessions_unavailable", issue))
        } else if !engine.transcripts.hasLoadedSessionIndex { state = .waiting(on: "conversation index") }
        else { state = .ready }
        return Input(id: id, contact: contact, helper: helper, agentName: engine.persona.displayName,
            lines: owner.lines[id] ?? [], flight: owner.flight(for: id), waiting: owner.waiting.contains(id),
            sessions: engine.transcripts.sessions.map(\.id), state: state, isWhole: owner.isWhole(id))
    }

    @concurrent static func observe(_ key: FaceKey, engine: NativeAgentEngine) async {
        await engine.contactThreads.start()
        await engine.contactThreads.startHelpers(engine: engine)
        switch key {
        case .contactThread(let id):
            let looker = UUID()
            await engine.contactThreads.look(at: id, by: looker)
            await EngineFaceProjection.watch(read: { input(id, engine: engine) }) { input in
                await engine.face.post(thread(input), at: key)
            }
            await engine.contactThreads.lookAway(looker)
        case .helperRuns(let raw):
            guard let id = UUID(uuidString: raw) else {
                await engine.face.post(HelperRunsFace(helper: raw, runs: [],
                    state: .unavailable(failure("helper_identity_invalid", "Choose a helper from the checked directory."))), at: key)
                return
            }
            await EngineFaceProjection.watch(read: { runsInput(id, engine: engine) }) { helper, state, represented in
                var rows: [PartFace.Row] = []
                if let helper {
                    for entry in helper.sortedEntries where !represented.contains(entry.id) {
                        rows.append(BotsFace.runRow(entry, brief: helper.definition.briefVersion))
                        if rows.count == 40 { break }
                    }
                }
                guard !Task.isCancelled else { return }
                await engine.face.post(HelperRunsFace(helper: raw, runs: rows, state: state), at: key)
            }
        default: break
        }
    }

    static func thread(_ input: Input) -> ContactThreadFace {
        let id = input.id
        let name = input.contact?.name ?? input.helper?.definition.name
        var value = ContactThreadFace(contact: id, lines: [], linkedSessions: [], partialReply: nil, flight: nil,
            waiting: [], queued: [], state: input.state,
            subtitle: (input.contact?.via ?? input.helper.map(helperSubtitle)).map(safe),
            sendRestriction: input.contact?.sendRestriction.map(safe))
        guard let name else { return value }
        value.label = safe(name)
        if input.agentName.isEmpty && (input.lines.contains(where: { $0.fromAgent && !$0.byPerson })
            || input.flight?.queued.contains(where: { !$0.byPerson }) == true) {
            value.state = .unavailable(failure("contact_identity_unavailable", "The resident agent's profile must be read before naming these messages."))
            return value
        }
        value.lines = input.lines.map { line in
            let speaker = (line.byPerson ? "You" : line.fromAgent ? input.agentName : name) + (line.door.map { " · " + $0 } ?? "")
            var shownLine = FaceThreadLine(id: line.id, speaker: safe(speaker), text: safe(line.text), date: line.at, standing: line.standing.map(shown))
            shownLine.helperEntry = line.resultID?.uuidString
            return shownLine
        }
        if id.hasPrefix("peer:") {
            let owner = String(id.dropFirst(5))
            value.linkedSessions = input.sessions.filter { $0 != ContactThread.session(owner: owner) && $0.hasPrefix(ContactThread.prefix(owner: owner)) }
        }
        if value.lines.isEmpty && value.linkedSessions.isEmpty, input.state == .ready {
            value.emptyText = input.contact?.lastActivityAt == nil
                ? "Nothing has passed with \(safe(name)) yet." : "Earlier activity is recorded, but no messages are retained here."
        }
        guard let flight = input.flight else {
            if input.waiting { value.waiting = [row("waiting", title: name, detail: "Waiting for reply", state: "waiting")] }
            return value
        }
        let liveLine = flight.partial != nil ? "Writing…" : flight.working ? "Working…" : "Waiting for \(name)…"
        value.flight = FaceContactFlight(record: flight.recordID, session: flight.scope, isRunning: flight.inFlight, liveLine: safe(liveLine))
        value.partialReply = input.waiting ? flight.partial.map(safe) : nil
        if input.waiting || flight.unsettled && !flight.queued.isEmpty {
            let liveLine = input.waiting ? liveLine : "I can’t tell whether \(name) got the message before these. Stop lets them go."
            let rowID = "flight:" + flight.recordID
            value.waiting.append(row(rowID, title: name, detail: flight.live?.note.map { liveLine + "\n" + $0 } ?? liveLine,
                state: flight.stop?.state ?? "waiting", date: flight.live?.startedAt))
            if flight.stop == nil { value.commands[rowID] = .stop(contact: id, record: flight.recordID) }
        }
        if let stop = flight.stop {
            if !stop.detail.isEmpty {
                value.waiting.append(row("stop:" + flight.recordID, title: stop.title, detail: stop.detail, state: stop.state))
            }
        }
        value.queued = flight.queued.map { queued in
            let state: String
            let detail: String
            switch queued.state {
            case .queued: state = "queued"; detail = queued.waitingForMac ? "Waiting for the Mac to be free" : "Queued · sends when \(name) answers"
            case .sending: state = "sending"; detail = "Sending…"
            case .held(let reason): state = "held"; detail = reason
            case .notSent(let reason):
                state = "not_sent"; detail = reason
                value.commands[queued.id] = .resend(contact: id, item: queued.id, session: flight.scope)
            }
            return row(queued.id, title: queued.byPerson ? "You" : input.agentName, detail: queued.text + "\n\n" + detail,
                state: state, date: queued.at)
        }
        return value
    }

    @MainActor private static func runsInput(_ id: UUID, engine: NativeAgentEngine)
        -> (BotsShelfRecord?, FaceReadState, Set<UUID>) {
        let owner = engine.contactThreads
        let helper = owner.helpers.first { $0.id == id }
        let state: FaceReadState
        if let issue = owner.helpersRefreshError ?? helper?.runReadIssue {
            state = .unavailable(failure("helper_history_unavailable", issue))
        } else if !owner.helpersLoaded { state = .waiting(on: "helper history") }
        else if helper == nil {
            state = .unavailable(failure("helper_not_found", "I can’t find this helper. I’ve kept the saved results."))
        } else { state = .ready }
        let represented = Set((owner.lines[ContactThreadReadouts.key(id)] ?? []).compactMap(\.resultID))
        return (helper, state, represented)
    }

    private static func helperSubtitle(_ helper: BotsShelfRecord) -> String {
        let timing = helper.definition.paused ? "Paused" : helper.cadence
        return helper.standing.told?.fellShort == true ? timing + " · " + helper.statusWord : timing
    }

    private static func shown(_ standing: AgentMessageStanding) -> ContactMessageStanding {
        ContactMessageStanding(word: safe(standing.word), detail: standing.detail.map(safe))
    }

    private static func row(_ id: String, title: String, detail: String?, state: String, date: Date? = nil) -> PartFace.Row {
        PartFace.Row(id: id, title: safe(title), detail: detail.map(safe), value: state, at: date.map(NativeTimestampFormat.plainZulu), actions: [])
    }
    private static func safe(_ value: String) -> String { NativeAppSecretRedactor.redactText(value) }
    private static func failure(_ code: String, _ message: String) -> WireFailure {
        FaceActRouter.failure(code, safe(message))
    }
}

public struct ContactThreadDocument: Sendable {
    public let face: ContactThreadFace
    public let messages: [ChatMessage]
    public let parts: [(apart: Int, rows: Range<Int>)]
}

extension EngineFaceThreadProjection {
    static func stretches(_ ask: ConversationAsk?, of input: Input) -> [Range<Int>]? {
        let count = input.lines.count
        var places: [String: Int] = [:]
        for (place, line) in input.lines.enumerated() { places[line.id] = place }
        var start = max(0, count - AgentContactThreads.pageLines)
        if let tail = ask?.tail {
            let place = places[tail.from]
            if !input.isWhole, place.map({ $0 < tail.before }) ?? true { return nil }
            if let place { start = place - min(place, max(0, tail.before)) }
        }
        let newest = start..<count
        guard let ask, ask.reachesAway else { return [newest] }
        if !input.isWhole {
            let reaches = switch ask.reaching {
            case .message(let message)?: places[message] != nil
            case .row?: false
            case nil: true
            }
            guard reaches, ask.away.allSatisfy({ stretch in
                places[stretch.from].map { $0 >= stretch.before } == true && places[stretch.through ?? stretch.from] != nil
            }) else { return nil }
        }
        var kept = TranscriptsFacade.away(ask, places: places, of: count, before: start)
        if let last = kept.last, last.upperBound == start { kept[kept.count - 1] = last.lowerBound..<count } else { kept.append(newest) }
        return kept
    }
}

extension NativeAgentEngine {
    @concurrent public func contactThreadDocument(_ contact: String, asked ask: ConversationAsk? = nil) async -> ContactThreadDocument {
        var input = await contactThreads.thread(contact) { EngineFaceThreadProjection.input(contact, engine: self) }
        var stretches = EngineFaceThreadProjection.stretches(ask, of: input)
        if stretches == nil, input.state == .ready {
            input = await contactThreads.thread(contact, whole: true) { EngineFaceThreadProjection.input(contact, engine: self) }
            input.isWhole = true
            stretches = EngineFaceThreadProjection.stretches(ask, of: input)
        }
        let ranges = stretches ?? [0..<input.lines.count]
        var parts: [(apart: Int, rows: Range<Int>)] = [], end = input.isWhole ? 0 : -1, laid = 0
        for range in ranges {
            parts.append((range.lowerBound - end, laid..<(laid + range.count)))
            (end, laid) = (range.upperBound, laid + range.count)
        }
        input.lines = ranges.flatMap { input.lines[$0] }
        let face = EngineFaceThreadProjection.thread(input)
        if face.lines.count != laid { parts = [(0, 0..<face.lines.count)] }
        let shown = Dictionary(input.lines.filter { !$0.views.isEmpty }.map { ($0.id, $0) }, uniquingKeysWith: { _, later in later })
        var lines = face.lines
        if let partial = face.partialReply, let speaker = face.label {
            lines.append(FaceThreadLine(id: "live:" + contact, speaker: speaker, text: partial, date: nil))
            parts[parts.count - 1].rows = parts[parts.count - 1].rows.lowerBound..<lines.count
        }
        let messages = lines.map { line in
            var message = ChatMessage(id: line.id, role: "system", content: "**\(line.speaker)**\n\n\(line.text)",
                createdAt: line.date.map(NativeTimestampFormat.plainZulu) ?? "")
            if let shown = shown[line.id] {
                message.sessionId = shown.session
                var metadata = ChatMessageMetadata()
                metadata.views = shown.views
                message.metadata = metadata
            }
            return message
        }
        return ContactThreadDocument(face: face, messages: messages, parts: parts)
    }

    @concurrent public func contactThreadMessage(_ contact: String, id: String) async throws -> ChatMessage {
        let document = await contactThreadDocument(contact, asked: ConversationAsk(session: "contact:" + contact, stretches: [], reaching: .message(id), holding: [:]))
        switch document.face.state {
        case .unavailable(let issue): throw issue
        case .waiting(let owner):
            throw FaceActRouter.failure("contact_history_waiting", "Wait for \(owner) to be read before opening this message.")
        case .ready: break
        }
        guard let message = document.messages.first(where: { $0.id == id }) else {
            throw FaceActRouter.failure("contact_message_not_found", "This message is absent from the checked contact thread.")
        }
        return message
    }
}
