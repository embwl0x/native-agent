import BodyRuntime
import Foundation
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `BodyFaceTranscripts+Answer.swift` | The watch answers from its latest reading against the order and digests the window acknowledged. Opening, reaching and mismatched answers take a fresh reading and return the full order |

extension BodyFaceTranscripts {
    struct Answered: Sendable {
        let base: ConversationAnswer.Base
        let stretches: [ConversationAnswer.Stretch]
        let digests: [String]
        let above: [TranscriptQuietLine]
    }

    func answer(_ ask: ConversationAsk) async throws -> ConversationAnswer {
        try Self.check(ask.session)
        do {
            let answer = try await read(ask)
            await letGo(ask.session)
            return answer
        } catch {
            await letGo(ask.session)
            throw error
        }
    }

    private func read(_ ask: ConversationAsk) async throws -> ConversationAnswer {
        let session = ask.session
        let reach = ConversationAsk(session: session, stretches: ask.stretches, reaching: ask.reaching, holding: [:])
        let previous = answers[session]
        let reading: ConversationReading, revision: ConversationRevision
        let matched = previous != nil && previous?.base == ask.base && asked[session] == reach
        if matched, let current = reads[session]?.known, current.reach == reach, current.count >= (ask.base?.revision.count ?? 0) {
            (reading, revision) = (current.reading, ConversationRevision(life: life, count: current.count))
        } else {
            if Self.contact(session) == nil { try await self.reach(ask) }
            asked[session] = reach
            (reading, revision) = try await take(session)
        }
        let made = try await maker.rows(reading.standing.rows, in: session, standing: reading.standing)
        let opening = ChatSession.opening(of: session, among: engine.transcripts.sessions)
        let (answer, next) = await Self.answer(ask, reading, revision, made, opening: opening, against: matched ? previous : nil)
        try Task.checkCancellation()
        if shows(session), asked[session] == reach, answers[session]?.base == previous?.base {
            answers[session] = next
            let stretches = next.stretches.enumerated().compactMap { index, part -> ConversationAsk.Stretch? in
                guard let first = part.order.first else { return nil }
                return .init(from: first, through: index == next.stretches.count - 1 ? nil : part.order.last)
            }
            asked[session] = ConversationAsk(session: session, stretches: stretches, reaching: nil, holding: [:])
        }
        return answer
    }

    @concurrent private static func answer(_ ask: ConversationAsk, _ reading: ConversationReading, _ revision: ConversationRevision,
                                            _ made: [HeldRow], opening: TranscriptQuietLine?, against previous: Answered?) async -> (ConversationAnswer, Answered) {
        let stretches = reading.standing.parts.map { ConversationAnswer.Stretch(apart: $0.apart, order: made[$0.rows].map(\.id)) }
        var answer = ConversationAnswer(session: ask.session, revision: revision, stretches: [], rows: [],
            above: [opening, reading.gapIsAbove ? gapLine : nil].compactMap { $0 }, missing: ask.reaching.map { !$0.isAmong(stretches, writing: reading.writing) } ?? false)
        let next = Answered(base: answer.base, stretches: stretches, digests: made.map(\.digest), above: answer.above)
        guard let previous else {
            answer.stretches = stretches
            answer.rows = made.filter { ask.holding[$0.id] != $0.digest }
            return (answer, next)
        }
        var edits = ConversationAnswer.Changes(from: previous.base)
        edits.aboveChanged = previous.above != next.above
        if !edits.aboveChanged { answer.above = [] }
        let spans = stretches.map(ConversationAnswer.Span.init)
        if spans != previous.stretches.map(ConversationAnswer.Span.init) { edits.spans = spans }
        var digests = previous.digests
        if previous.stretches != stretches {
            let difference = made.map(\.id).difference(from: previous.stretches.flatMap(\.order))
            edits.removed = ranges(difference.removals)
            edits.inserted = ranges(difference.insertions)
            for range in edits.removed.reversed() { digests.removeSubrange(range) }
            for range in edits.inserted {
                digests.insert(contentsOf: next.digests[range], at: range.lowerBound)
                answer.rows += made[range]
            }
        }
        for index in made.indices where digests[index] != next.digests[index] {
            edits.replaced.append(index)
            answer.rows.append(made[index])
        }
        answer.changes = edits
        return (answer, next)
    }

    private nonisolated static func ranges(_ changes: [CollectionDifference<String>.Change]) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        for change in changes {
            let index: Int
            switch change {
            case .insert(let offset, _, _), .remove(let offset, _, _): index = offset
            }
            if let last = ranges.last, last.upperBound == index { ranges[ranges.count - 1] = last.lowerBound..<(index + 1) }
            else { ranges.append(index..<(index + 1)) }
        }
        return ranges
    }

    func reaching(_ ask: ConversationAsk?) -> TranscriptReach {
        ask?.tail.map { TranscriptReach.through(message: $0.from, before: $0.before) } ?? .latest(TranscriptsFacade.pageRows)
    }

    func reach(_ ask: ConversationAsk) async throws {
        let session = ask.session, transcripts = engine.transcripts
        let changed = opened.insert(session).inserted ? await engine.agents.refreshDotSession(session) : false
        _ = try await transcripts.refreshDisplayedMessages(sessionId: session, cached: !changed, reaching: reaching(ask))
        var held = transcripts.displayedTranscript(for: session), rows = held.messages.count
        while !held.isComplete, let first = held.messages.first, TranscriptGrouping.inRun(first) {
            try Task.checkCancellation()
            rows += TranscriptsFacade.pageRows
            _ = try await transcripts.refreshDisplayedMessages(sessionId: session, reaching: .latest(rows))
            held = transcripts.displayedTranscript(for: session)
        }
    }

    func newest(_ rows: [ChatMessage], of ask: ConversationAsk) -> Int {
        var start = max(0, rows.count - TranscriptsFacade.pageRows)
        if let tail = ask.tail, let place = rows.lastIndex(where: { $0.id == tail.from }) { start = place - min(place, max(0, tail.before)) }
        return TranscriptGrouping.runStart(rows, at: start)
    }
}
