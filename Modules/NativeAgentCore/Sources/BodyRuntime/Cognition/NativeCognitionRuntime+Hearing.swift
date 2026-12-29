import DeskCore
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `NativeCognitionRuntime+Hearing.swift` | Hold what came in with words against everything open, once: nearness picks the few worth asking about, one question to the agent's own model says which it ends or breaks, and each owner follows; what could not be asked stays owed until the model or the embedder answers again |

extension NativeCognitionRuntime {
    static func caresListen(to happening: Happening) -> Bool {
        happening.bringsWords && !AgentConversationStore.carriesNoReply(happening)
    }

    public func enriched(_ experience: Experience) async {
        guard !isAdmissionClosed else { return }
        handoff { [weak self] in
            guard let self else { return }
            _ = await self.hear(experience, asking: true)
            await self.tellMovedCares()
        }
    }

    func hold(_ experience: Experience) {
        handoff { [weak self] in await self?.heldAndWeighed(experience) }
    }

    private func heldAndWeighed(_ experience: Experience) async {
        let owedBefore = attention.newsOwed
        let hearing = await hear(experience, asking: true)
        if owedBefore, hearing.near != nil { await hearOwedNews() }
        if experience.happening?.owed == false, attention.opened, !attention.asleep {
            await weigh([experience], mode: "awake", hearings: [experience.id: hearing])
        } else { await tellMovedCares() }
    }

    func tellMovedCares() async {
        guard attention.caresMoved else { return }
        attention.caresMoved = false
        await caresSourceChanged()
    }

    func hear(_ experience: Experience, asking: Bool) async -> HappeningHearing {
        guard asking else { return await listen(to: experience, asking: false) }
        let summaries = experience.happening?.summaries ?? 0
        let key = summaries == 0 ? experience.id : experience.id + ":summary:" + String(summaries)
        if let running = attention.hearings[key] { return await running.value }
        let before = attention.lastHearing
        let hearing = Task {
            _ = await before?.value
            return await self.listen(to: experience, asking: true)
        }
        attention.hearings[key] = hearing
        attention.lastHearing = hearing
        let heard = await hearing.value
        attention.hearings[key] = nil
        return heard
    }

    private struct Brought: Sendable {
        let experience: Experience
        let happening: Happening
        let at: Date
        let content: String
        let passages: [(index: Int, text: String)]
        let senders: [String]
        let sources: Set<String>
    }

    private func brought(_ experience: Experience, after summaries: Int?) -> Brought? {
        guard let happening = experience.happening, Self.caresListen(to: happening), let at = DeskClock.parseISO(experience.at) else { return nil }
        var content = happening.heard, senders: [String] = []
        var passages: [(index: Int, text: String)] = []
        if let letters = happening.letters {
            for (index, letter) in letters.enumerated() where letter.withdrawn != true {
                if let summaries, (letter.enriched ?? 0) <= summaries { continue }
                guard let text = happening.passage(index) else { continue }
                passages.append((index, text))
                if !letter.who.isEmpty { senders.append(letter.who) }
            }
            if !passages.isEmpty { content = passages.map { $0.text }.joined(separator: "\n") }
        } else if !["world", "self"].contains(happening.who) {
            senders = [happening.who]
        }
        var sources = Set((happening.peers ?? []) + (happening.elevated ?? []) + (experience.steeredBy ?? []))
        if happening.kind == .returned {
            let send = happening.once.hasPrefix("reply:") ? happening.cause.map(HeldSends(dataRoot: dataRoot).read) : nil
            if let contact = send?.sent?.contact { sources.insert(contact) }
            if let name = send?.sent?.name { senders = [name] }
            let called = AgentPeerStore(dataRoot: dataRoot).names(of: Array(sources))
            senders += called.filter { !senders.contains($0) }
            if let said = send?.answered?.text ?? happening.shows { content += "\n" + said }
        }
        return Brought(experience: experience, happening: happening, at: at, content: content, passages: passages, senders: senders, sources: sources)
    }

    static func countedByTheUser(dataRoot: URL, at now: Date) async throws -> [Counted] {
        let plans = try await MemoryStore.resolvedStorage(dataRoot: dataRoot).standingPlans(at: now)
            .filter { $0.speaker == CognitiveCare.ownerKey }.map { Counted($0) }
        let desk = try await DeskStore(dataRoot: dataRoot).liveState()
        let steps = desk.items.flatMap { item -> [Counted] in
            guard let entry = MyQueue.entry(item) ?? MyQueue.causalEntry(item) else { return [] }
            guard entry.step.canRun, !MyQueue.isOver(entry, at: now) else { return [] }
            if let wait = entry.step.causalWait, !entry.item.waitsOnParty, let since = DeskClock.parseISO(wait.since) {
                return wait.trigger.topics.map { Counted(entry, topic: $0, since: since) }
            }
            guard case .news(let topic)? = entry.item.nextMove.when, let since = MyQueue.listeningSince(entry) else { return [] }
            return [Counted(entry, topic: topic, since: since)]
        }
        return plans + steps
    }

    private func listen(to experience: Experience, asking: Bool) async -> HappeningHearing {
        guard !isAdmissionClosed, !Task.isCancelled else { attention.newsOwed = true; return HappeningHearing() }
        let root = dataRoot
        do {
            let previous = try await Attention.heard(experience.id, dataRoot: root)
            let summaries = previous?.objectValue?["summaries"]?.exactIntegerValue ?? 0
            let more = previous != nil && summaries < (experience.happening?.summaries ?? 0)
            guard let news = brought(experience, after: more ? summaries : nil) else { return HappeningHearing(near: []) }
            let own = await substrate.ownCounted(hearing: news.content, questions: news.sources.allSatisfy { PeerDataTaint.ownerTrusts(root, $0) })
            if let told = previous, !more {
                var hearing = await substrate.hear(news.content, from: [], open: [])
                hearing.near = Self.touched(told, among: own)
                return try await settleOwn(hearing.near ?? [], in: hearing, source: experience.id)
            }
            let theirs = try await Self.countedByTheUser(dataRoot: root, at: now()).filter { $0.since.map { $0 < news.at } != false }
            let prior = previous?.objectValue?["touched"]?.arrayValue ?? []
            let settledKeys = Set(prior.compactMap { $0.objectValue?["key"]?.stringValue })
            let open = news.happening.canAnswer ? (own + theirs).filter { !settledKeys.contains($0.key) } : []
            let hearing = await substrate.hear(news.content, from: news.senders, open: open)
            guard let near = hearing.near else { attention.newsOwed = true; return hearing }
            var touched: [Match] = [], unanswered: String?
            if !near.isEmpty {
                guard asking, backgroundThinkingEnabled, await mayThink(with: "memory") else {
                    attention.newsOwed = true
                    var unasked = hearing
                    unasked.near = nil
                    return unasked
                }
                let judge = MindMemoryJudgment(makeLLMClient: { NativeAgentEngine.makeSharedLLMClient(dataRoot: root) })
                do {
                    let answers = try await judge.touched(by: news.content, from: news.senders.isEmpty ? "the world" : news.senders.joined(separator: ", "),
                                                          at: news.at, among: near.map(\.counted), passages: news.passages)
                    for answer in answers {
                        let one = near[answer.index]
                        let match = HappeningHearing.Near(counted: one.counted, passage: answer.words, standout: one.standout, bar: one.bar)
                        touched.append(Match(near: match, breaks: answer.breaks, source: answer.source))
                    }
                } catch let failure as AfterTurnMemoryFailure where failure.reason.isAboutTheReading {
                    unanswered = failure.reason.rawValue
                    attentionFailed("counted", subject: experience.id, error: failure)
                }
            }
            return try await settle { [touched, unanswered] in
                try await self.follow(touched, prior: prior, asked: near, unanswered: unanswered, hearing: hearing, news: news)
            }
        } catch {
            attention.newsOwed = true
            attentionFailed("news", subject: experience.id, error: error)
            return HappeningHearing()
        }
    }

    private func settleOwn(_ touched: [HappeningHearing.Near], in hearing: HappeningHearing, source: String) async throws -> HappeningHearing {
        let settled = try await substrate.settle(touched, in: hearing, source: source)
        if settled.movedCares { attention.caresMoved = true }
        return settled
    }

    private struct Match: Sendable {
        let near: HappeningHearing.Near
        let breaks: Bool
        let source: Int?
    }

    private func follow(_ touched: [Match], prior: [JSONValue], asked: [HappeningHearing.Near], unanswered: String?,
                        hearing: HappeningHearing, news: Brought) async throws -> HappeningHearing {
        var released = false
        for match in touched {
            let near = match.near
            let letter = match.source.flatMap { news.happening.letters?[$0] }
            switch near.counted.owner {
            case .plan(let plan): try await follow(plan, match: match, letter: letter, news: news)
            case .step(let entry, let topic): released = try await release(entry, topic: topic, words: near.passage, letter: letter, news: news) || released
            case .question, .stance: continue
            }
        }
        if released { await startPursuitRefresh() }
        let settled = try await settleOwn(touched.map(\.near), in: hearing, source: news.experience.id)
        let told: [JSONValue] = touched.map { one in
            var row: [String: JSONValue] = ["key": .string(one.near.counted.key), "does": .string(one.breaks ? "breaks" : "ends"),
                                            "words": .string(one.near.passage), "bar": .double(one.near.bar)]
            row["source"] = one.source.map { .int(Int64($0)) }
            if one.near.standout.isFinite { row["standout"] = .double(one.near.standout) }
            return .object(row)
        }
        var row: [String: JSONValue] = ["asked": .array(asked.map { .string($0.counted.key) }), "touched": .array(prior + told)]
        let summaries = news.happening.summaries
        if summaries > 0 { row["summaries"] = .int(Int64(summaries)) }
        row["unanswered"] = unanswered.map(JSONValue.string)
        try await ExperienceStore.at(dataRoot).note([try attentionDetail(Attention.heardKind, subject: news.experience.id, row: row, at: now(),
            once: "attention.heard:" + news.experience.id + (summaries > 0 ? ":summary:" + String(summaries) : ""))], durable: true)
        return settled
    }

    private static func touched(_ told: JSONValue, among open: [Counted]) -> [HappeningHearing.Near] {
        guard case .array(let rows)? = told.objectValue?["touched"] else { return [] }
        return rows.compactMap { row in
            guard let row = row.objectValue, let one = open.first(where: { $0.key == row["key"]?.stringValue }), let words = row["words"]?.stringValue,
                  let bar = row["bar"]?.numberValue(coercingStrings: false, finiteOnly: true) else { return nil }
            return .init(counted: one, passage: words, standout: row["standout"]?.numberValue(coercingStrings: false, finiteOnly: true) ?? bar, bar: bar)
        }
    }

    static func mailRead(_ letter: Happening.Letter?) -> DoorCall? {
        guard let mail = letter?.mail else { return nil }
        var target: [String: JSONValue] = ["message_id": .int(mail.row)]
        target["expected_message_id"] = mail.header.map(JSONValue.string)
        target["expected_account_id"] = mail.account.map(JSONValue.string)
        return DoorCall("mail.recent", ["message_id": .object(target)])
    }

    static func readOriginal(_ letter: Happening.Letter?) throws -> String {
        guard let call = mailRead(letter) else { return "" }
        return " app " + (try JSONValue.fromEncodable(call.input).serialize(pretty: false))
    }

    private func follow(_ plan: MemoryPlan, match: Match, letter: Happening.Letter?, news: Brought) async throws {
        let words = match.near.passage, breaks = match.breaks
        let who = news.happening.letters == nil ? news.senders.first : letter?.who
        let ending = MemoryEnding(at: news.at, by: "world", words: words, record: news.experience.id, who: who, open: letter?.link,
                                  source: match.source)
        let memory = MemoryStore.resolvedOwner(dataRoot: dataRoot), context = MemoryWriteContext(turn: nil, senseReads: nil, telling: nil)
        let fingerprint = MemoryManagerLane.contentFingerprint(plan.statement)
        guard breaks else {
            try await memory.endMemory(id: plan.id, fingerprint: fingerprint, ending: ending, context: context)
            return
        }
        guard try await memory.breakPlan(id: plan.id, fingerprint: fingerprint, by: ending, context: context) else { return }
        let happening = news.happening, elevated = happening.elevated ?? []
        let passage = match.source.flatMap { happening.passage($0) } ?? (happening.letters == nil ? news.content : words)
        let original = try Self.readOriginal(letter)
        try await Attention.postChecked(Happening(.body, subject: "counted:" + plan.id, door: happening.door, who: "self",
            words: "Something the user counts on just broke: " + plan.words, once: "counted.broke:" + plan.id + ":" + news.experience.id,
            peers: news.sources.subtracting(elevated).sorted(), elevated: elevated, shows: """
                What the user said: \(plan.statement)
                What would have ended it: \(plan.ends)
                What came in\(who.map { " from " + $0 } ?? ""), at \(NativeTimestampFormat.local(news.at)):
                \(EvidenceFrame.quoted(TurnSecretRedactor.redactText(passage)))
                Their words: "\(words)".\(original)
                I tell the user once. Their plan stays open until they or something else ends it.
                """, cause: news.experience.id, taskAccess: happening.taskAccess), dataRoot: dataRoot)
    }

    private func release(_ entry: MyQueue.Entry, topic: String, words: String, letter: Happening.Letter?, news: Brought) async throws -> Bool {
        let root = dataRoot, happening = news.happening, elevated = happening.elevated ?? []
        let quote = try words + Self.readOriginal(letter)
        return try await MyQueue.releaseNews(entry, topic: topic, quote: quote, door: happening.door, record: news.experience.id,
            peers: news.sources.subtracting(elevated).sorted(), elevated: elevated, access: happening.taskAccess,
            canReleaseTainted: { $0.say == nil && ($0.action == nil || PartWakeCoordinator.habitReadsOnly($0, dataRoot: root)) },
            store: DeskStore(dataRoot: root), at: now())
    }

    func hearOwedNews() async {
        guard !isAdmissionClosed else { return }
        attention.newsOwed = false
        do {
            let at = now()
            let earliest = try await Self.countedByTheUser(dataRoot: dataRoot, at: at).compactMap(\.since).min()
            for experience in try await Attention.unheard(since: earliest, at: at, dataRoot: dataRoot) {
                guard !isAdmissionClosed, !Task.isCancelled else { return }
                guard experience.happening.map(Self.caresListen) == true else { continue }
                guard await hear(experience, asking: true).near != nil else { break }
            }
        } catch {
            attention.newsOwed = true
            attentionFailed("news", subject: "desk", error: error)
        }
        await tellMovedCares()
    }

    func hearOwed() async {
        await weighWaiting(mode: "awake")
        await hearOwedNews()
        await MindStream.compareUncompared(cognition: self)
    }

    public func embedderReturned() {
        guard !isAdmissionClosed, attention.opened else { return }
        handoff { [weak self] in await self?.hearOwed() }
    }
}
