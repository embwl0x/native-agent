import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import Synchronization
// Blueprint: | `SavedRow.swift` | `SavedRow`: what is held of one saved row. Its words, who and when, the facts readers choose rows by, whether files stand with it or were shown by it, the views shown in it (each read on its own, one that cannot be read kept as a view whose drawing is missing), what its call came to, the settled line it stands behind, and the bytes it was found in, those of the notes that lie on it among them; the rest is read from those bytes when someone opens it, and is the row as it is now |

final class SavedRow: Sendable {
    enum Source: Sendable {
        case held(JSONValue?)
        case file(TranscriptFile, [TranscriptFile.Place], isLine: Bool)
    }

    private struct State: Sendable {
        var renderings: [(address: String?, names: [String: String], row: SessionHistoryPromptRenderer.Renderable?)] = []
        var speech: ReplyText?
        var work: ChatTranscriptEvidenceRendering.Work?
        var settled: (as: String, marks: [UInt64], row: HistoryChatMessage?)?
        var laid = 0
        var opened = false
    }

    private static let marks = Atomic<UInt64>(0)
    private static let factKeys: Set<String> = [
        MessageViewpoint.key, CrossedMessage.reading, CrossedMessage.invocation, CrossedMessage.trace,
        "origin", "envelope", "mechanicalKind", "kind", "partial", "completionState", "runId", "questionRunId", "earlierRunIds", "answerFor", "dotClientUserMessageID", "sendState", "sendFacts",
        "awaitingConsumption", MessageDelivery.key, "byPerson", "unattested", "untrusted_sources", "turnTraceId", "workingCommentaryChars", "resultDelivery",
        "interactionId", "interactionSessionId", "personMessageID", "codexCompletion", "attribution", AnswerGround.key, AnswerGround.readingKey, DraftRevision.key, FramedReply.key,
    ]
    private static let heldFields: [String: Set<String>] = [
        "envelope": ["surface", "agent", "userId", "chatId", "threadId", "correlationId", "declaredRemote", "senderIsNotOwner", "answerExperienceID"],
        "codexCompletion": ["deliveryId", "requestDigest"],
        DraftRevision.key: ["answer", "version"],
    ]

    let mark = SavedRow.marks.add(1, ordering: .relaxed).newValue
    let line: ContactThread.Line
    let id: String?
    let identity: String?
    let content: String
    let session: String?
    let savedSession: String?
    let savedSource: String?
    let hasWords: Bool
    let isMessage: Bool
    let hasAttachments: Bool
    let hasShown: Bool
    let views: [ShownView]
    let interactionID: String?
    let shape: SessionHistoryPromptRenderer.Shape
    let place: Int?
    let print: UInt64
    let heldBytes: Int
    private let source: Source
    private let state = Mutex(State())

    init(_ fields: [String: JSONValue], in session: String?, from source: Source, print: UInt64 = 0, role: String? = nil, content: String? = nil, timestamp: String? = nil) {
        let metadata = fields["metadata"]?.objectValue
        var line = ContactThread.Line(fields, role: role, text: content, timestamp: timestamp)
        line.metadata = metadata.map(Self.facts) ?? [:]
        self.line = line
        id = fields["id"]?.stringValue
        identity = ContactThread.identity(in: fields)
        self.content = content ?? fields["content"]?.stringValue ?? ""
        let recorded = fields["sessionId"]?.stringValue
        let sharedSession = session.flatMap { name in recorded.map { name.utf8.elementsEqual($0.utf8) } } ?? false
        savedSession = sharedSession ? session : recorded
        savedSource = fields["source"]?.stringValue
        hasWords = fields["role"]?.stringValue != nil && fields["content"]?.stringValue != nil
        self.session = session ?? savedSession
        isMessage = !line.id.isEmpty && hasWords && line.provenanceFailure == nil
        hasAttachments = metadata?["attachments"]?.arrayValue?.isEmpty == false
        hasShown = metadata?["shown"]?.arrayValue?.isEmpty == false
        views = Self.views(metadata?["views"], on: line.id)
        interactionID = metadata?[InlineInteractionWire.metadataKey]?.objectValue?["id"]?.stringValue
        shape = .init(role: line.role, fields: fields)
        if case .file(_, let places, _) = source { place = places.first?.range.lowerBound } else { place = nil }
        self.print = print
        heldBytes = [line.id, self.content, line.timestamp, line.run, sharedSession ? nil : savedSession].reduce(1_024) { $0 + ($1?.heldBytes ?? 0) }
            + JSONValue.object(line.metadata).heldBytes
        self.source = source
    }

    private static func views(_ saved: JSONValue?, on row: String) -> [ShownView] {
        let entries: [JSONValue] = switch saved {
        case nil, .null?: []
        case .array(let entries)?: entries
        case let whole?: [whole]
        }
        return entries.enumerated().map { index, entry in
            if let view = try? entry.decoded(as: ShownView.self) { return view }
            let unread = "unread-\(row)-\(index)"
            return ShownView(pane: unread, showing: unread, title: entry.objectValue?["title"]?.stringValue ?? "a view")
        }
    }

    deinit {
        if case .file(let file, _, _) = source {
            let (laid, opened) = state.withLock { ($0.laid, $0.opened) }
            if opened { DecodedRows.close(mark) }
            file.lay(-laid)
        }
    }

    static func value(in bytes: Data) throws -> JSONValue {
        guard bytes.first != UInt8(ascii: "{") || bytes.last != UInt8(ascii: "}") else { return try JSONValue.parseUTF8(bytes.bytes) }
        let words = Data(String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        return try JSONValue.parseUTF8(words.bytes)
    }

    private static func facts(_ metadata: [String: JSONValue]) -> [String: JSONValue] {
        var facts: [String: JSONValue] = [:]
        for (name, value) in metadata {
            guard let index = factKeys.firstIndex(of: name) else { continue }
            let key = factKeys[index]
            if case .object(let fields) = value, let held = heldFields[key] {
                facts[key] = .object(fields.filter { held.contains($0.key) })
            } else { facts[key] = value }
        }
        if let malformed = metadata["attachments"], malformed.arrayValue == nil { facts["attachments"] = malformed }
        return facts
    }

    var isOver: Bool {
        guard case .file(let file, _, _) = source else { return false }
        return file.isOver
    }

    func saved(keeping: Bool) throws -> JSONValue? {
        switch source {
        case .held(let value): return value
        case .file(let file, let places, let isLine):
            if let open = DecodedRows.row(mark) { return open }
            let lines = try file.open(places), value = isLine ? try Self.value(in: lines[0]) : .object(try Self.noted(lines))
            if keeping {
                state.withLock { $0.opened = true }
                DecodedRows.keep(value, as: mark)
            }
            return value
        }
    }

    static func noted(_ lines: [Data]) throws -> [String: JSONValue] {
        try lines.reduce(into: [:]) { row, line in
            guard case .object(let fields) = try value(in: line) else { throw CocoaError(.fileReadCorruptFile) }
            let note = TranscriptNote(fields)
            row = row.isEmpty ? note?.row ?? fields : TranscriptNote.laid(note?.patch ?? [:], over: row)
        }
    }

    func written() throws -> Data? {
        guard case .file(let file, let places, let isLine) = source else { return nil }
        return isLine ? try file.open(places).first : try saved(keeping: false)?.serializedData(pretty: false)
    }

    func bound(_ saved: JSONValue?) -> JSONValue? {
        guard let session, session != savedSession, case .object(var fields)? = saved else { return saved }
        fields["sessionId"] = .string(session)
        return .object(fields)
    }

    func rendered(_ names: [String: String], address: String? = nil, _ build: () throws -> SessionHistoryPromptRenderer.Renderable?) throws
        -> SessionHistoryPromptRenderer.Renderable? {
        if let known = state.withLock({ $0.renderings.first { $0.address == address && $0.names == names } }) { return known.row }
        let row = try build(), bytes = row?.heldBytes ?? 0
        lay { state in
            guard !state.renderings.contains(where: { $0.address == address && $0.names == names }) else { return 0 }
            let past = state.renderings.count > 1 ? state.renderings.removeFirst().row?.heldBytes ?? 0 : 0
            state.renderings.append((address: address, names: names, row: row))
            return bytes - past
        }
        return row
    }

    func worked(_ build: () throws -> ChatTranscriptEvidenceRendering.Work) rethrows -> ChatTranscriptEvidenceRendering.Work {
        if let known = state.withLock({ $0.work }) { return known }
        let work = try build()
        lay { state in
            guard state.work == nil else { return 0 }
            state.work = work
            return work.heldBytes
        }
        return work
    }

    func settled(as form: String, from rows: [HistoryChatMessage], _ build: () throws -> HistoryChatMessage?) rethrows -> HistoryChatMessage? {
        let marks = rows.map(\.mark)
        if let known = state.withLock({ $0.settled }), known.as == form, known.marks == marks { return known.row }
        var row = try build()
        lay { state in
            if let known = state.settled, known.as == form, known.marks == marks {
                row = known.row
                return 0
            }
            let past = state.settled?.row?.row.heldBytes ?? 0
            state.settled = (form, marks, row)
            return (row?.row.heldBytes ?? 0) - past
        }
        return row
    }

    func speechLine() throws -> ContactThread.Line {
        var spoken = line
        if hasAttachments { spoken.metadata = try saved(keeping: true)?.objectValue?["metadata"]?.objectValue ?? [:] }
        if let said = state.withLock({ $0.speech }) {
            spoken.speech = said
        } else {
            let said = line.speech
            spoken.speech = said
            lay { state in
                guard state.speech == nil else { return 0 }
                state.speech = said
                return said.value.heldBytes
            }
        }
        return spoken
    }

    private func lay(_ keep: (inout State) -> Int) {
        let kept = state.withLock { state -> (file: TranscriptFile, bytes: Int)? in
            let bytes = keep(&state)
            guard case .file(let file, _, _) = source, bytes != 0 else { return nil }
            state.laid += bytes
            return (file, bytes)
        }
        if let kept { kept.file.lay(kept.bytes) }
    }
}
