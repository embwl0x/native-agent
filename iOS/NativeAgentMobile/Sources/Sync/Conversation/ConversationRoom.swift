import Foundation
import NativeAgentShared
// Blueprint: | `ConversationRoom.swift` | One conversation as its records stand: the saved rows, the answers still being written, what became of each of the user's messages and the ones the Mac has not taken |

struct ConversationRoom: Equatable, Sendable {
    struct Growing: Equatable, Sendable {
        let run: String
        let line: String?
        var invocation: String?
        var at: Date
    }

    struct Asked: Equatable, Sendable {
        let taken: Date?
        var isOpen: Bool
        var isUntaken: Bool
        var isSaved: Bool
        var during: ZoneMessage.During?
        var ending: ZoneMessage.Ending?
        var joined: String?
        var joinedAfter: SpokenPosition?
    }

    private(set) var records: [ChatMessageRecord] = []
    private(set) var askSessions: Set<String> = []
    private(set) var messages: [ChatMessage] = []
    private(set) var publishedIDs: Set<UUID> = []
    private(set) var growing: [UUID: Growing] = [:]
    private(set) var asked: [String: Asked] = [:]
    private(set) var untaken: [ChatMessage] = []
    var hasNewer = false
    var firstName: String?
    var lastName: String?
    private(set) var hasOlder = false
    private(set) var readingLimit: Int?
    private var continuousFrom = 0
    var consecutiveMessages: ArraySlice<ChatMessage> { messages[continuousFrom...] }
    var readError: String?

    init(readError: String? = nil) { self.readError = readError }

    init(_ pieces: [ConversationPiece], hasOlder: Bool) {
        self.hasOlder = hasOlder
        var previous: String? = hasOlder ? nil : ""
        for piece in pieces {
            if let state = piece.asked { asked[piece.id.uuidString] = state }
            if piece.isUntaken {
                untaken += piece.messages
                continue
            }
            let missing = piece.follows.map { previous != nil && $0 != previous } ?? false
            let incomplete = piece.record?.role.isEmpty != false
            if missing || incomplete {
                if readingLimit == nil { readingLimit = records.count }
                continuousFrom = messages.count + (incomplete ? piece.messages.count : 0)
            }
            previous = piece.name
            messages += piece.messages
            if let growing = piece.growing { self.growing[piece.id] = growing }
            guard let record = piece.record else { continue }
            records.append(record)
            if let source = record.face?.answers?.session, source != record.sessionId { askSessions.insert(source) }
            if !record.role.isEmpty { publishedIDs.insert(record.mobileMessageID) }
        }
        for run in Set(messages.filter(\.isTerminalReply).compactMap(\.runId)) where asked[run]?.isUntaken == false { asked[run]?.isOpen = false }
    }

    var openRuns: Set<String> {
        Set(asked.filter { $0.value.isOpen && !$0.value.isUntaken }.keys).union(growing.values.map(\.run))
    }

    func growth(since old: ConversationRoom) -> (id: UUID, text: String)? {
        guard messages.count == old.messages.count,
              let index = messages.indices.first(where: { messages[$0].text != old.messages[$0].text }),
              messages[index].isStreaming, Self.hasWords(old.messages[index].text), Self.hasWords(messages[index].text) else { return nil }
        let id = messages[index].id
        guard let before = old.growing[id], let after = growing[id],
              before.at.addingTimeInterval(MobileWorkActivity.holds) > Date.now, after.at >= before.at else { return nil }
        var grown = old
        grown.growing[id]?.at = after.at
        grown.messages[index].text = messages[index].text
        return grown == self ? (messages[index].id, messages[index].text) : nil
    }

    private static func hasWords(_ text: String) -> Bool {
        TranscriptGrouping.readableText(text).contains { !$0.isWhitespace }
    }

    func answer(to run: String) -> ChatMessage? {
        messages.last { $0.isTerminalReply && $0.runId == run && publishedIDs.contains($0.id) }
    }

    func holds(_ run: String) -> Bool { asked[run] != nil || messages.contains { $0.runId == run } }
}

struct ConversationPiece: Sendable {
    let id: UUID
    let name: String
    let follows: String?
    let isUntaken: Bool
    var messages: [ChatMessage] = []
    var record: ChatMessageRecord?
    var growing: ConversationRoom.Growing?
    var asked: ConversationRoom.Asked?

    init?(_ thing: ZoneThing, secret: Data) {
        guard let piece = try? Self(reading: thing, secret: secret) else { return nil }
        self = piece
    }

    init?(reading thing: ZoneThing, secret: Data) throws {
        guard thing.kind == .message, thing.isSealed(with: secret) else { throw CocoaError(.fileReadCorruptFile) }
        var body = try thing.read(ZoneMessage.self)
        let ownName = thing.name.split(separator: ".").last.map(String.init) ?? thing.name
        if body.row?.id.isEmpty == true { body.row?.id = ownName }
        if body.row?.createdAt.isEmpty == true { body.row?.createdAt = NativeTimestampFormat.fractionalZulu(thing.at) }
        let named = body.row?.id ?? body.sent?.id ?? ownName
        id = UUID(uuidString: named) ?? TranscriptMessageID.derived(named)
        name = thing.name
        follows = body.follows
        isUntaken = thing.pen == .user
        guard body.withdrawn != true else { return nil }
        if let row = body.row, let line = body.growing {
            var answer = ChatMessage(id: id, role: .assistant, text: row.content, isStreaming: true,
                                     attachments: (row.metadata?.attachments ?? []).map { ChatAttachmentSummary($0) }, runId: row.runId)
            answer.at = body.times.firstWord
            answer.kept = line.kept
            messages = [answer]
            growing = row.runId.map { .init(run: $0, line: line.line, invocation: line.invocation, at: thing.at) }
        } else if let row = body.row {
            let whole = try ChatMessageRecord.canonical(row)
            messages = try ChatMessage.projectChatRecords([whole])
            if row.role.isEmpty, !messages.isEmpty { messages[0].at = body.times.finished ?? body.times.pressed ?? thing.at }
            record = whole
        } else if let sent = body.sent, sent.metadata?["suppressUserAppend"] != "true" {
            messages = [.pending(id: id, run: sent.id, text: sent.text, handed: sent.handed, held: InHand.sent(in: sent.metadata ?? [:]),
                                 attachments: Self.attachments(sent), at: body.times.pressed ?? thing.at)]
        }
        if body.times.pressed != nil, body.row?.role != "assistant" {
            asked = .init(taken: body.times.taken, isOpen: body.times.finished == nil && body.ending == nil && body.joined == nil, isUntaken: isUntaken,
                          isSaved: body.row != nil, during: body.during, ending: body.ending, joined: body.joined,
                          joinedAfter: body.row?.metadata?.joinedAfter)
        }
        if let ending = body.ending, !ending.words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            var note = ChatMessage(id: TranscriptMessageID.derived("ending:" + id.uuidString), role: .assistant, text: ending.words, runId: id.uuidString)
            note.completionState = ["error", "rejection"].contains(ending.state) ? "failed" : "incomplete"
            note.at = body.times.finished
            if let file = body.files?.first(where: { $0.attachment == ending.file }) {
                var whole = ChatAttachmentSummary(id: file.attachment, name: file.name, type: "file", mime: "text/plain", byteSize: file.bytes)
                whole.holder = id.uuidString
                note.attachments = [whole]
            }
            messages.append(note)
        }
        if let files = body.files, !files.isEmpty {
            for row in messages.indices {
                for slot in messages[row].attachments.indices {
                    let attachment = messages[row].attachments[slot].id
                    messages[row].attachments[slot].file = ConversationFile(attachment, in: files, record: thing.name)
                }
            }
        }
    }

    private static func attachments(_ message: BridgeMessage) -> [ChatAttachmentSummary] {
        (message.attachments ?? []).map { attachment in
            var summary = ChatAttachmentSummary(attachment, fallbackName: attachment.type == "image" ? "Photo" : "Attachment")
            if summary.base64?.isEmpty == true { summary.base64 = nil }
            return summary
        }
    }
}
