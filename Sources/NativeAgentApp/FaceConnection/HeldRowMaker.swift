import BodyRuntime
import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `HeldRowMaker.swift` | `HeldRowMaker`: the one maker of a `HeldRow` from a saved message and what it stands among, without what a window never draws; each row of a shown conversation is remembered with its digest while its message, what stands beside it, the Desk titles and the undo it names and its files are unchanged |

actor HeldRowMaker {
    private struct Made {
        let message: ChatMessage
        let beside: RowBeside
        let files: [SnapshotTailOpLog.FileStamp?]
        let row: HeldRow

        func stands(_ message: ChatMessage, _ beside: RowBeside, _ files: [SnapshotTailOpLog.FileStamp?]) -> Bool {
            self.files == files && self.beside == beside && self.message == message
        }
    }

    private var made: [String: [String: Made]] = [:]

    func rows(_ messages: [ChatMessage], in session: String, standing: ConversationStanding) async throws -> [HeldRow] {
        var rows: [HeldRow] = []
        for message in messages {
            try Task.checkCancellation()
            let beside = standing.beside[message.id] ?? RowBeside(), files = Self.files(of: message)
            if let held = made[session]?[message.id], held.stands(message, beside, files) { rows.append(held.row); continue }
            let shaped = await Self.shaped(message), drawn = Self.drawn(shaped, beside: beside, standing: standing)
            let row = try HeldRow(drawn, things: Self.things(shaped, beside: beside))
            made[session, default: [:]][message.id] = Made(message: message, beside: beside, files: files, row: row)
            rows.append(row)
        }
        return rows
    }

    func forget(_ session: String) { made[session] = nil }

    @concurrent static func live(_ messages: [ChatMessage], standing: ConversationStanding, pictures: Bool = true) async throws -> [HeldRow] {
        try messages.map { message in
            try Task.checkCancellation()
            let beside = standing.beside[message.id] ?? RowBeside()
            return HeldRow(live: drawn(message, beside: beside, standing: standing), things: things(message, beside: beside, pictures: pictures))
        }
    }

    @concurrent private static func shaped(_ message: ChatMessage) async -> ChatMessage {
        var shaped = message
        for (index, attachment) in (message.metadata?.attachments ?? []).enumerated() where attachment.shape == nil {
            guard TranscriptAttachmentKind(type: attachment.type) == .file, let path = attachment.path else { continue }
            shaped.metadata?.attachments?[index].shape = await Sight.shape(of: URL(fileURLWithPath: path))
        }
        return shaped
    }

    private static func files(of message: ChatMessage) -> [SnapshotTailOpLog.FileStamp?] {
        (message.metadata?.attachments ?? []).map { attachment in
            attachment.path.flatMap { SnapshotTailOpLog.fileStamp(URL(fileURLWithPath: $0)) }
        }
    }

    private static func drawn(_ message: ChatMessage, beside: RowBeside, standing: ConversationStanding) -> ChatMessageRecord {
        let metadata = message.metadata.map { saved in
            var kept = saved
            (kept.inputJSON, kept.resultSummary, kept.beforeContent, kept.afterContent, kept.shown) = (nil, nil, nil, nil, nil)
            return kept
        }
        var drawn = ChatMessageRecord(id: message.id, sessionId: message.sessionId, role: message.role, content: message.content,
            createdAt: message.createdAt, runId: message.runId, source: message.source, metadata: metadata)
        var face = standing.isThread ? TranscriptRowFace.plain(message) : beside.step?.face ?? TranscriptRowFace.read(message)
        if let checked = beside.checkedChanges { face.changes = checked }
        if face.seat == .right { face.line = beside.line }
        if message.metadata?.interactionMirror != nil { face.alone = true }
        if !message.inlineCards.isEmpty { face.cards = message.inlineCards.map(\.model.id) }
        if !beside.open.isEmpty { face.open = beside.open }
        if !beside.under.isEmpty { face.under = beside.under }
        (face.answers, face.trouble) = (beside.answers, beside.trouble)
        drawn.face = face
        return drawn
    }
}
