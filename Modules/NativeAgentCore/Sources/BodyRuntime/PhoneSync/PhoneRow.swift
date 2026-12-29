import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `PhoneRow.swift` | `PhoneRow`: one saved row as the phone draws it, made in one pass with its credentials taken out: whose it is and its words, what a step left changed, its card and the last drawings of its views, with what it read from outside its saved bytes to be drawn (`PhoneSources`). `form` names how it draws and rises when the same row would come out differently. A step's input and result stay on the Mac |

enum PhoneRow {
    private struct Said: Codable {
        var metadata: ChatMessageMetadata?
        var face: TranscriptRowFace?
    }

    static let form = 10

    private static let viewByteLimit = 48 * 1024
    private static let unprepared = "This row could not be prepared for the phone."

    static func draw(_ message: ChatMessage, as id: String, root: URL, from sources: PhoneSources, answering ask: ReturnedWords?)
        -> (row: ChatMessageRecord, read: [PhoneSources.Source: String]?) {
        var message = message
        message.metadata?.shown = nil
        var read: [PhoneSources.Source: String] = [:]
        func reads(_ source: PhoneSources.Source) { read[source] = sources.now(source) ?? PhoneSources.unread }
        var row = ChatMessageRecord(id: id, sessionId: message.sessionId, role: message.role,
            content: TurnSecretRedactor.redactText(message.content), createdAt: message.createdAt, runId: message.runId,
            source: message.source, metadata: nil)
        do {
            let attachments = message.metadata?.attachments ?? []
            for path in attachments.compactMap(\.path) { reads(.file(path)) }
            var shown = Self.face(of: message, sendWord: { id in
                reads(.send(id))
                return sources.sends?[id]
            }) { handle in
                reads(.title(handle))
                return sources.titles?[handle]
            }
            if let steps = message.metadata?.undoSteps {
                shown.changes = shown.changes?.map { change in
                    guard let step = steps.first(where: { $0.id == change.receipt }), step.trashed,
                          message.metadata?.undone?[step.id] == nil || message.metadata?.undone?[step.id]?.outcome == .unknown else { return change }
                    for path in UndoState.places(step) { reads(.file(path)) }
                    let state: UndoState
                    do { state = try UndoState.trash(step, root: root) }
                    catch { state = .unavailable("I can't check that item on the Mac.") }
                    return state.showing(change, button: false)
                }
            }
            if message.role == "assistant", let ask {
                shown.answers = InHand(.words, line: "", message: NativeAgentEngine.phoneMessageID(ask.message), session: ask.session)
            }
            let said = try redacted(Said(metadata: metadata(of: message, root: root), face: shown)).decoded(as: Said.self)
            (row.metadata, row.face) = (said.metadata, said.face)
            if let choice = row.metadata?.readOn, !choice.matches(row.content) || choice != message.metadata?.readOn {
                row.metadata?.readOn = nil
            }
            if let saved = row.metadata?.answerEdge,
               !saved.matches(row.content) || saved != message.metadata?.answerEdge {
                row.metadata?.answerEdge = nil
            }
            let views = message.metadata?.views ?? []
            for view in views { reads(.view(view)) }
            row.viewFacesJSON = try drawn(views.compactMap { sources.views[$0.showing] })
            if !message.inlineCards.isEmpty || message.metadata?.interactionMirror != nil { reads(.card(message.id)) }
            if let card = try sources.cards[message.id]?.get() {
                row.interactionJSON = card.interaction
                row.interactionDescriptorJSON = card.descriptor
                row.interactionSessionID = card.session
                row.cardFaceJSON = card.face
            }
            return (row, read)
        } catch {
            row.metadata = nil
            row.face = TranscriptRowFace(seat: TranscriptRowFace.plain(message).seat, line: unprepared,
                changes: message.role == "tool" ? [TranscriptChange(about: "row:" + message.id, act: "row",
                    title: unprepared, said: String(describing: error), left: true)] : nil)
            return (row, nil)
        }
    }

    private static func metadata(of message: ChatMessage, root: URL) -> ChatMessageMetadata? {
        guard var metadata = message.metadata else { return nil }
        metadata.inHand?.told = nil
        metadata.inHand?.path = nil
        metadata.undoSteps = nil
        metadata.undone = nil
        (metadata.inputJSON, metadata.resultSummary, metadata.beforeContent, metadata.afterContent) = (nil, nil, nil, nil)
        if let attachments = metadata.attachments {
            let studio = MakeStudio(dataRoot: root)
            metadata.attachments = attachments.map { attachment in
                var kept = attachment
                kept.preview = nil
                kept.shape = kept.shape?.onPhone
                if kept.made == nil, let path = kept.path, path.hasPrefix(studio.root.path + "/"),
                   let place = try? studio.place(of: URL(fileURLWithPath: path), made: nil) {
                    kept.made = MadeVersion(ref: place.meta.ref, version: place.version.n)
                }
                return kept
            }
        }
        return metadata
    }

    private static func face(of message: ChatMessage, sendWord: (String) -> String?, deskTitle: (String) -> String?) -> TranscriptRowFace {
        var face = TranscriptRowFace.read(message, sendWord: sendWord, deskTitle: deskTitle)
        if message.role == "user", let outcome = message.metadata?.crossedOutcome { face.under = [outcome] }
        if message.role == "system", message.content == TranscriptGap.words { face.quiet = true }
        face.changes = face.changes?.map { change in
            var change = change
            (change.tile, change.was) = (nil, nil)
            if change.act == "files.trash", let receipt = change.receipt { change.about = "trash:" + receipt }
            if change.link?.hasPrefix("file:") == true { change.link = nil }
            return change
        }
        return face
    }

    private static func drawn(_ drawings: [ViewDrawing]) throws -> String? {
        let faces = try drawings.map { try redacted($0) }
            .filter { try $0.serialize(pretty: false).utf8.count <= viewByteLimit }
        return faces.isEmpty ? nil : try JSONValue.array(faces).serialize(pretty: false)
    }

    static func text(_ value: some Encodable) throws -> String {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try redacted(value, encoder: encoder).serialize(pretty: false)
    }

    private static func redacted(_ value: some Encodable, encoder: JSONEncoder = JSONEncoder()) throws -> JSONValue {
        try JSONValue.parse(encoder.encode(value)).mapStrings(TurnSecretRedactor.redactText)
    }
}
