import BodyRuntime
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `BodyFaceTranscripts+Reading.swift` | One reading of a conversation or a contact's thread: its messages with what each stands among (what is out, what a return answers, the undo still held, its cards' Inbox rows, its views' drawings, what a session its newest answer stood on came to since), whether it waits on the user and the newest thing the agent said in it |

struct ConversationReading: Sendable {
    let session: String
    var state = FaceReadState.ready
    let transcript: TranscriptReadout
    let standing: ConversationStanding
    var writing: String?
    var said: SaidWords?
    var waits: Bool?
    var trouble = false
    var gapIsAbove = false
    var links = Links()

    struct Links: Sendable {
        var titles: [String: String?] = [:]
        var turns: Set<String> = []
        var items: [WhatIsOut.Item] = []

        func relevant(_ out: WhatIsOut) -> [WhatIsOut.Item] {
            out.items.filter { item in
                guard let turn = item.turn, item.quote != nil else { return false }
                return turns.contains(turn)
            }
        }

        func changed(in out: WhatIsOut) -> Bool {
            titles.contains { out.titles[$0.key] != $0.value } || relevant(out) != items
        }
    }

    @MainActor func writingRow(searchingWith engine: NativeAgentEngine? = nil) async throws -> HeldRow? {
        guard let writing, var message = transcript.messages.last(where: { $0.id == writing }) else { return nil }
        if let now = engine?.transcripts.streamingTailBox(forMessage: writing).content { message.content = now }
        return try await HeldRowMaker.live([message], standing: standing, pictures: engine == nil).last
    }
}

extension BodyFaceTranscripts {
    private struct Around: Sendable {
        var standing: ConversationStanding
        var writing: String?
        var busy: Bool
        var out: WhatIsOut
        var previous: [String: RowBeside]
        var answers: [String: InHand]
        var inbox: PartFaceSnapshot?
        var drawings: [String: ViewDrawing]
        var since: [SinceAnswer]
        var newest: TranscriptReadout
    }

    nonisolated static func contact(_ session: String) -> String? {
        guard session.hasPrefix("contact:") else { return nil }
        let id = String(session.dropFirst(8))
        return id.isEmpty ? nil : id
    }

    func reading(_ session: String, whole: TranscriptReadout? = nil) async throws -> ConversationReading {
        if let contact = Self.contact(session) { return await thread(contact, session: session) }
        let newest = whole ?? engine.transcripts.displayedTranscript(for: session)
        let busy = engine.turns.busySessions.contains(session)
        let writing = engine.turns.streamingBubbleID(for: session)
        let laid = try await self.laid(newest, asked: whole == nil ? asked[session] : nil, writing: writing, session: session)
        let transcript = laid.transcript, messages = transcript.messages
        let standing = ConversationStanding(rows: laid.rows, parts: laid.parts, gap: transcript.gap)
        let deliveries = Set(messages.compactMap(\.metadata?.answersDelivery)).filter { $0.hasPrefix("return:") }
        let owed = deliveries.filter { returned[$0] == nil }
        if !owed.isEmpty { returned.merge(await engine.asksAnswered(by: owed)) { _, now in now } }
        var asks: [String: ReturnedWords] = [:]
        for delivery in deliveries { asks[delivery] = returned[delivery] ?? nil }
        let answers: [String: InHand] = asks.isEmpty ? [:] : await engine.wordsAnswered(asks)
        let views = messages.flatMap { $0.metadata?.views ?? [] }
        let drawings: [String: ViewDrawing] = views.isEmpty ? [:] : await engine.panes.drawings(session: session, views: views)
        let inbox = Self.asks(messages) ? await engine.pages.standing(page: "inbox") : nil
        let read = reads[session]
        let around = Around(standing: standing, writing: writing, busy: busy, out: engine.out.out,
            previous: read?.known?.reading.standing.beside ?? [:], answers: answers,
            inbox: inbox, drawings: drawings, since: read?.since ?? [], newest: newest)
        var reading = try await Self.reading(session, transcript, around, engine: engine)
        reading.gapIsAbove = laid.gapIsAbove
        return reading
    }

    private struct Laid {
        var transcript: TranscriptReadout
        var rows: [ChatMessage]
        var parts: [ConversationStanding.Part]
        var gapIsAbove: Bool
    }

    private func laid(_ newest: TranscriptReadout, asked ask: ConversationAsk?, writing: String?, session: String) async throws -> Laid {
        let start = ask.map { self.newest(newest.messages, of: $0) } ?? 0
        let tail = start == 0 ? newest.messages : Array(newest.messages[start...])
        let rows = writing.map { id in tail.filter { $0.id != id } } ?? tail
        let saved = newest.isComplete ? 0 : max(1, (engine.transcripts.sessions.first { $0.id == session }?.messageCount ?? 0) - newest.messages.count)
        var laid = Laid(transcript: newest, rows: rows, parts: [.init(apart: start + saved, rows: 0..<rows.count)],
            gapIsAbove: newest.gap.map { start == 0 ? $0.after == nil : newest.messages[start - 1].id == $0.after } ?? false)
        laid.transcript.messages = tail
        laid.transcript.isComplete = newest.isComplete && start == 0
        guard let ask, ask.reachesAway else { return laid }
        let away = try await engine.transcripts.stretches(ask, before: tail.first?.id)
        (laid.rows, laid.parts) = ([], [])
        var end = 0
        for part in away.parts {
            laid.parts.append(.init(apart: part.range.lowerBound - end, rows: laid.rows.count..<(laid.rows.count + part.messages.count)))
            laid.rows += part.messages
            end = part.range.upperBound
        }
        if end == away.newest, let last = laid.parts.indices.last {
            laid.parts[last].rows = laid.parts[last].rows.lowerBound..<(laid.rows.count + rows.count)
        } else { laid.parts.append(.init(apart: away.newest - end, rows: laid.rows.count..<(laid.rows.count + rows.count))) }
        laid.transcript.messages = laid.rows + tail
        laid.rows += rows
        if laid.transcript.gap == nil { (laid.transcript.gap, laid.gapIsAbove) = (away.gap, away.gapIsAbove) }
        else if !away.parts.isEmpty { laid.gapIsAbove = laid.transcript.gap?.after == nil && laid.parts.first?.apart == 0 }
        return laid
    }

    nonisolated static func asks(_ messages: [ChatMessage]) -> Bool {
        messages.contains { !$0.inlineCards.isEmpty || $0.metadata?.isPendingApproval == true }
    }

    @concurrent private static func reading(_ session: String, _ transcript: TranscriptReadout, _ around: Around,
                                            engine: NativeAgentEngine) async throws -> ConversationReading {
        let messages = transcript.messages
        var standing = around.standing, beside: [String: RowBeside] = [:]
        var links = ConversationReading.Links()
        let sends: [String: String]? = messages.contains(where: AgentMessageStanding.mentionsSend)
            ? try? AgentMessageStanding.words(in: session, root: engine.dataRoot) : [:]
        let queued = around.busy && messages.contains { $0.metadata?.awaitingConsumption == true }
        let stopped = messages.reduce(into: Set<String>()) { runs, message in
            guard message.role == "assistant", let run = message.runId else { return }
            if message.macChatCancelled { runs.insert(run) } else { runs.remove(run) }
        }
        let (inbox, issue) = await inboxRows(around.inbox, shownIn: messages, engine: engine)
        for message in messages {
            try Task.checkCancellation()
            var row = RowBeside()
            if message.metadata?.toolName != nil {
                let step: RowBeside.Step
                if let held = around.previous[message.id]?.step, held.stands(message, titles: around.out.titles, sends: sends) {
                    step = held
                } else {
                    step = RowBeside.Step(message, titles: around.out.titles, sends: sends)
                }
                row.step = step
                if let metadata = message.metadata, metadata.undoSteps != nil, let changes = step.face.changes {
                    if around.writing != nil, let prior = around.previous[message.id], prior.step === step {
                        row.checkedChanges = prior.checkedChanges
                    } else { row.checkedChanges = await engine.checkedChanges(changes, metadata: metadata) }
                }
                links.titles.merge(step.titles) { first, _ in first }
            }
            if message.role == "user" {
                if let outcome = message.metadata?.crossedOutcome { row.under.append(outcome) }
                if queued, message.metadata?.awaitingConsumption == true { row.line = "Waiting" }
                else if let run = message.metadata?.receivingRun ?? message.runId, stopped.contains(run) { row.line = "Stopped partway" }
            }
            for shown in message.metadata?.views ?? [] { row.drawings[shown.showing] = around.drawings[shown.showing] }
            for card in message.inlineCards {
                let id = "interaction:" + card.interaction.id
                row.asked[id] = inbox[id]
                if card.model.needsAttention { row.issue = issue }
            }
            if message.metadata?.isPendingApproval == true, let approval = message.metadata?.approvalId {
                row.asked[approval] = inbox[approval]
                row.issue = issue
            }
            if row != RowBeside() { beside[message.id] = row }
        }
        say(messages, around, links: &links, into: &beside)
        if let after = transcript.gap?.after {
            beside[after, default: .init()].under.append(gapLine)
        }
        for since in around.since {
            beside[since.message, default: .init()].under.append(TranscriptQuietLine(id: "since-" + since.message + "-" + since.link, words: since.words, place: since.link))
        }
        let trouble = ChatTurnFailure.read(around.newest.messages)
        if let trouble {
            beside[trouble.message.id, default: .init()].trouble = .init(words: trouble.failure.line(),
                retries: !trouble.message.id.hasPrefix(MacChatTurnRuntime.syntheticErrorIDPrefix)
                    && (!around.newest.isComplete && !around.newest.messages.contains { $0.role == "user" }
                        || MacChatRetrySnapshot.capture(target: trouble.message, messages: around.newest.messages,
                                                        sessionId: session, isSyntheticNotice: false) != nil))
        }
        standing.beside = beside
        let waiting = around.newest.messages.contains {
            $0.metadata?.isPendingApproval == true || $0.inlineCards.contains { $0.model.needsAttention }
        }
        return ConversationReading(session: session, transcript: transcript, standing: standing, writing: around.writing,
            said: said(around.newest.messages, writing: around.writing, waiting: waiting),
            waits: waiting ? true : (around.newest.isComplete ? false : nil), trouble: trouble != nil, links: links)
    }

    nonisolated static let gapLine = TranscriptQuietLine(id: TranscriptBlockID.gap, words: TranscriptGap.words, apart: true)

    private nonisolated static func say(_ messages: [ChatMessage], _ around: Around, links: inout ConversationReading.Links,
                                        into beside: inout [String: RowBeside]) {
        let turns = Dictionary(grouping: messages.filter { $0.role == "assistant" }, by: { $0.metadata?.turnTraceId ?? "" })
        links.turns = Set(turns.keys)
        links.turns.remove("")
        links.items = links.relevant(around.out)
        for item in links.items {
            guard let turn = item.turn, let quote = item.quote,
                  let row = turns[turn]?.first(where: { $0.id != around.writing && OpenWords.says(quote, $0.content) }) else { continue }
            beside[row.id, default: .init()].open.append(OpenWords(id: item.id, link: item.link, title: item.title, quote: quote,
                                                                   stands: item.stands, waits: item.waits))
        }
        var told: Set<String> = []
        for row in messages where row.role == "assistant" {
            guard let delivery = row.metadata?.answersDelivery, let held = around.answers[delivery], held.message != row.id,
                  told.insert(delivery).inserted else { continue }
            beside[row.id, default: .init()].answers = held
        }
    }

    private nonisolated static func said(_ messages: [ChatMessage], writing: String?, waiting: Bool) -> SaidWords? {
        guard let message = messages.last(where: {
            $0.role == "assistant" && ($0.content.contains { !$0.isWhitespace } || $0.metadata?.attachments?.isEmpty == false)
        }) else { return nil }
        let words = message.content.trimmingCharacters(in: .whitespacesAndNewlines)
        let asks = words.split(whereSeparator: \.isNewline).last?.contains("?") == true
        return SaidWords(id: message.metadata?.turnTraceId ?? message.id, message: message.id, writing: writing == message.id,
                         length: words.count, asks: asks || waiting)
    }

    @concurrent private static func inboxRows(_ snapshot: PartFaceSnapshot?, shownIn messages: [ChatMessage], engine: NativeAgentEngine) async
        -> (rows: [String: PartFace.Row], issue: PartCallError?) {
        var shown: Set<String> = [], asking: Set<String> = []
        for message in messages {
            for card in message.inlineCards {
                shown.insert("interaction:" + card.interaction.id)
                if card.model.needsAttention { asking.insert("interaction:" + card.interaction.id) }
            }
            if message.metadata?.isPendingApproval == true, let approval = message.metadata?.approvalId { asking.insert(approval) }
        }
        shown.formUnion(asking)
        guard !shown.isEmpty else { return ([:], snapshot?.error) }
        var rows = Dictionary((snapshot?.drawnFace?.allRows ?? []).filter { shown.contains($0.id) }.map { ($0.id, $0) },
                              uniquingKeysWith: { first, _ in first })
        do {
            for row in try await engine.inboxPutAwayRows(asking.subtracting(rows.keys)) { rows[row.id] = row }
            return (rows, snapshot?.error)
        } catch { return (rows, snapshot?.error ?? PartCallError(code: "inbox_unread", message: error.localizedDescription)) }
    }

    private func thread(_ contact: String, session: String) async -> ConversationReading {
        let document = await engine.contactThreadDocument(contact, asked: asked[session])
        var beside: [String: RowBeside] = [:]
        for (shownIn, messages) in Dictionary(grouping: document.messages.filter { $0.sessionId != nil && $0.metadata?.views != nil }, by: { $0.sessionId ?? "" }) {
            let found = await engine.panes.drawings(session: shownIn, views: messages.flatMap { $0.metadata?.views ?? [] })
            for message in messages {
                for view in message.metadata?.views ?? [] { beside[message.id, default: .init()].drawings[view.showing] = found[view.showing] }
            }
        }
        for line in document.face.lines {
            guard let standing = line.standing else { continue }
            beside[line.id, default: .init()].under = [TranscriptQuietLine(id: "standing-" + line.id, words: standing.word, detail: standing.detail)]
        }
        return ConversationReading(session: session, state: document.face.state, transcript: TranscriptReadout(messages: document.messages),
                                   standing: ConversationStanding(rows: document.messages, parts: document.parts.map { .init(apart: $0.apart, rows: $0.rows) },
                                                                  isThread: true, beside: beside))
    }
}
