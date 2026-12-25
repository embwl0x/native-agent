import BodyRuntime
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `BodyFaceTranscripts+Find.swift` | Words looked for in a shown conversation: its finder is read from the whole of it, made into the same rows a window holds, without publishing or paging any of it to the window, again only when what it was read from changed, and dropped when no reader looks for words or nobody shows the conversation; the reply being written is searched in its words as they stand |

extension BodyFaceTranscripts {
    func find(_ ask: TranscriptFindAsk) async throws -> TranscriptFindAnswer {
        let session = ask.session
        guard shows(session) else { throw BodyFaceServices.failure("conversation_not_shown", "Open the conversation before searching it.") }
        guard Self.contact(session) == nil else {
            throw BodyFaceServices.failure("contact_find_unavailable", "A contact's messages can't be searched here.")
        }
        guard let words = FindWords(ask.words) else {
            findings[session]?.readers.remove(ask.reader)
            if findings[session]?.readers.isEmpty == true { findings.removeValue(forKey: session)?.end() }
            return TranscriptFindAnswer()
        }
        let finding = findings[session] ?? TranscriptFinding()
        findings[session] = finding
        finding.readers.insert(ask.reader)
        let reading = try await self.reading(session)
        try await readDocument(finding, of: reading)
        let writing = try await reading.writingRow(searchingWith: engine)
        try Task.checkCancellation()
        guard findings[session] === finding else { throw CancellationError() }
        return await finding.finder.answer(ask, words, writing: writing)
    }

    private func readDocument(_ finding: TranscriptFinding, of reading: ConversationReading) async throws {
        let session = reading.session
        let inbox = await engine.pages.standing(page: "inbox")
        let views = await engine.panes.revisions(session: session)
        guard findings[session] === finding else { throw CancellationError() }
        let sight = TranscriptFinding.Sight(standing: reading.standing, views: views, inbox: inbox?.pageRevision)
        guard finding.read != sight else { return }
        if let reading = finding.reading, reading.sight == sight { return try await reading.task.value }
        let away = Set(views.filter { $0.live && $0.host != nil }.map(\.showing))
        let task = Task {
            if try await finding.finder.read({ try await self.source(session, away: away) }) { finding.read = sight }
        }
        finding.reading = (sight, task)
        defer { if finding.reading?.task == task { finding.reading = nil } }
        try await task.value
    }

    private func source(_ session: String, away: Set<String>) async throws -> TranscriptFinder.Source {
        let transcripts = engine.transcripts
        var whole = transcripts.displayedTranscript(for: session)
        if !whole.isComplete || whole.readStatus != .current {
            let read = try await transcripts.wholeTranscript(sessionID: session)
            whole = read.saved
            whole.messages = read.rows
        }
        let reading = try await self.reading(session, whole: whole)
        let rows = try await HeldRowMaker.live(whole.messages, standing: reading.standing, pictures: false)
        let gap = reading.transcript.gap
        let input = TranscriptPressInput(session: session, presentation: "conversation", stretches: [HeldStretch(apart: 0, rows: rows)],
            above: gap != nil && gap?.after == nil ? [Self.gapLine] : [], live: reading.writing.flatMap { id in rows.last { $0.id == id } },
            openingParagraphs: 1)
        let trouble = rows.compactMap { row in
            row.record.face?.trouble.map {
                FaceResolvedAttachment(id: TranscriptBlockID.trouble, message: row.id, kind: "trouble", title: "Reply failed", text: $0.words,
                                       resource: nil, card: nil, failure: nil)
            }
        }
        return .init(input: input, attachments: rows.flatMap(\.things) + trouble, things: await Self.stepThings(of: whole.messages), away: away)
    }

    @concurrent private static func stepThings(of messages: [ChatMessage]) async -> [String: [FaceResolvedAttachment]] {
        var things: [String: [FaceResolvedAttachment]] = [:]
        for message in messages where message.metadata?.shown?.isEmpty == false {
            things[TranscriptBlockID.shown(message.id)] = await HeldRowMaker.stepThings(message, pictures: false)
        }
        return things
    }
}
