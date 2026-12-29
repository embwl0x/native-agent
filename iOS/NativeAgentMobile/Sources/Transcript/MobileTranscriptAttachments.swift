import NativeAgentShared
import Observation
import SwiftUI
import UIKit

// Blueprint: | `MobileTranscriptAttachments.swift` | The phone's hosted attachment views on the Shared hosts: message and Inbox data, box, host, model and what each attachment draws, a movie, a document, a page or a 3D object as itself, a picture, file, table or shown view opened whole from where it stands, a shown view as its last drawing with its time or the words that it is on the Mac, what has not arrived in plain words, and a table whose rows make a chart (`TableChart`) turned to it and back by one press in its corner, its menu or for VoiceOver, left as its `TableLook` says |

@MainActor final class TranscriptAttachments: TranscriptAttachmentHosts<TranscriptAttachmentBox, Hosted<TranscriptAttachmentRoot>> {
    var look: (String) -> TableLook = { _ in TableLook() }
    private var data: TranscriptAttachmentData?
    let environment = HostedEnvironment()
    var actions = MobileTranscriptActions()

    func attachment(blockID: String, ref: TranscriptAttachmentRef, role: String) -> NSTextAttachment {
        retained(blockID: blockID, ref: ref, role: role, rebind: { box in
            box.model = data.map { TranscriptAttachmentModel(ref, in: $0) } ?? .unavailable("One moment")
        }) { resized in
            let box = TranscriptAttachmentBox(block: blockID, model: data.map { TranscriptAttachmentModel(ref, in: $0) } ?? .unavailable("One moment"),
                                              actions: { [weak self] in self?.actions ?? MobileTranscriptActions() }) { [look = self.look] in look(blockID) }
            box.resized = resized
            box.turns = { [weak self] in self?.turns(blockID) }
            let host = UIHostingController(rootView: Hosted(environment: environment, content: TranscriptAttachmentRoot(box: box)))
            host.sizingOptions = []
            host.safeAreaRegions = []
            host.view.backgroundColor = .clear
            if case .table = ref { host.view.clipsToBounds = true }
            box.source = host.view
            return (box, host)
        }
    }

    func update(_ data: TranscriptAttachmentData, columnWidth: CGFloat) {
        self.data = data
        refresh(columnWidth: columnWidth) { entry, _ in
            if case .table(let shown, _) = entry.box.model, case .table(let table) = entry.ref, shown == table { return false }
            let model = TranscriptAttachmentModel(entry.ref, in: data)
            guard model != entry.box.model else { return false }
            entry.box.model = model
            return true
        }
    }

    override func sighted(_ box: TranscriptAttachmentBox, _ inSight: Bool) {
        if box.inSight != inSight { box.inSight = inSight }
    }
}

struct TranscriptAttachmentData: Sendable {
    struct Place: Hashable, Sendable {
        let message: String
        let index: Int
    }

    var messages: [String: ChatMessage]
    var rowContent: [String: String] = [:]
    var asked: [String: String]
    var inbox: MobileTranscriptInbox
    var cards: [String: PartFace.Row] = [:]
    var views: [String: ViewDrawing] = [:]
    var pictures: [Place: UIImage] = [:]
    var undecoded: Set<Place> = []

    var cardSlots: [String: [String]] { messages.compactMapValues { $0.matter.map { [$0] } } }

    func readsInbox(_ matter: String) -> Bool {
        guard let card = cards[matter] else { return true }
        return card.tone == .attention
    }
}

@MainActor @Observable
final class TranscriptAttachmentBox {
    let block: String
    var model: TranscriptAttachmentModel
    var inSight = false
    var actions: MobileTranscriptActions { acts() }
    @ObservationIgnored var resized: () -> Void = {}
    @ObservationIgnored var turns: () -> Void = {}
    @ObservationIgnored weak var source: UIView?
    @ObservationIgnored private(set) lazy var look = given()
    private let acts: () -> MobileTranscriptActions
    private let given: () -> TableLook

    init(block: String, model: TranscriptAttachmentModel, actions: @escaping () -> MobileTranscriptActions, look: @escaping () -> TableLook) {
        self.block = block
        given = look
        self.model = model
        acts = actions
    }

    func open(_ thing: PhoneThing, from view: UIView? = nil) { actions.openThing(thing, view ?? source) }
}

struct TranscriptPiece: Equatable {
    let message: String
    let index: Int
    let attachment: ChatAttachmentSummary
    let picture: UIImage?
}

enum TranscriptAttachmentModel: Equatable {
    case matter(PartFace.Row)
    case table(ChatMarkdownTable, TranscriptTableContents)
    case image(TranscriptPiece)
    case images([TranscriptPiece])
    case voice(TranscriptPiece, transcript: String, isOwn: Bool)
    case file(TranscriptPiece)
    case envelope(String)
    case view(ViewDrawing, message: String)
    case viewElsewhere(String)
    case unavailable(String)

    init(_ ref: TranscriptAttachmentRef, in data: TranscriptAttachmentData) {
        switch ref {
        case .card(_, let matter):
            if var card = data.cards[matter] {
                if data.readsInbox(matter), let settled = data.inbox.rows[matter], data.inbox.waiting?.contains(matter) == false {
                    self = .matter(PartFace.Row(id: card.id, title: settled.title, detail: settled.detail, symbol: settled.symbol ?? card.symbol,
                        tone: settled.tone, actions: settled.cardAnswers))
                } else {
                    card.actions = nil
                    self = .matter(card)
                }
            } else {
                self = Self.said(matter, in: data) ?? .unavailable("This card hasn\u{2019}t reached this \(PhoneDevice.name) yet.")
            }
        case .approval(let id):
            self = data.asked[id].flatMap { Self.said($0, in: data) } ?? .unavailable("What I asked here hasn\u{2019}t reached this \(PhoneDevice.name) yet.")
        case .table(let table):
            self = .table(table, TranscriptTableContents(table))
        case .image(let messageID, let index):
            self = Self.piece(messageID, index, in: data).map { Self.image($0) } ?? .unavailable("This picture hasn\u{2019}t reached this \(PhoneDevice.name) yet.")
        case .voice(let messageID, let index):
            self = Self.piece(messageID, index, in: data).flatMap { piece in
                data.messages[messageID].map { message in
                    let utterance = piece.attachment.utterance
                    return Self.voice(piece, transcript: utterance?.correctedText ?? utterance?.text ?? message.text,
                                      isOwn: message.role == .user)
                }
            } ?? .unavailable("This voice note hasn\u{2019}t reached this \(PhoneDevice.name) yet.")
        case .file(let messageID, let index):
            self = Self.piece(messageID, index, in: data).map { Self.file($0) } ?? .unavailable("This file hasn\u{2019}t reached this \(PhoneDevice.name) yet.")
        case .envelope(let messageID):
            self = data.rowContent[messageID].map { Self.envelope($0) } ?? .unavailable("This reply hasn\u{2019}t reached this \(PhoneDevice.name) yet.")
        case .view(let message, let view):
            self = data.views[view.showing].map { Self.view($0, message: message) } ?? .viewElsewhere(view.title)
        case .images(let messageID, let indices):
            let found = indices.compactMap { Self.piece(messageID, $0, in: data) }
            self = found.isEmpty ? .unavailable("These pictures haven\u{2019}t reached this \(PhoneDevice.name) yet.") : .images(found)
        case .shown, .open, .settings:
            self = .unavailable("I showed this on your Mac.")
        case .trouble:
            self = .unavailable("This reply stopped before it was finished.")
        }
    }

    private static func said(_ matter: String, in data: TranscriptAttachmentData) -> Self? {
        guard var row = data.inbox.rows[matter] else { return nil }
        if data.inbox.waiting?.contains(matter) == true { row.actions = nil }
        return .matter(row)
    }

    private static func piece(_ messageID: String, _ index: Int, in data: TranscriptAttachmentData) -> TranscriptPiece? {
        guard let message = data.messages[messageID], message.attachments.indices.contains(index) else { return nil }
        return TranscriptPiece(message: messageID, index: index, attachment: message.attachments[index],
                               picture: data.pictures[.init(message: messageID, index: index)])
    }
}


struct TranscriptAttachmentRoot: View {
    let box: TranscriptAttachmentBox

    var body: some View {
        TranscriptAttachmentFrame(resized: { box.resized() }) { TranscriptAttachmentBody(box: box) }
    }
}

private struct TranscriptAttachmentBody: View {
    let box: TranscriptAttachmentBox

    @ViewBuilder var body: some View {
        switch box.model {
        case .matter(let row):
            MobileFaceRow(page: "inbox", row: row)
        case .table(_, let contents):
            let origin = TranscriptTableOrigin(conversation: box.actions.conversation, block: box.block)
            TranscriptTableView(contents: contents, look: box.look, origin: origin, turns: box.turns, resized: box.resized) {
                box.open(PhoneThing(.sheet(contents, box.look, origin)))
            }
        case .image(let piece):
            TranscriptImageAttachment(piece: piece) { box.open(.made(piece, in: box.actions.conversation), from: $0) }
        case .images(let pieces):
            TranscriptPictureGrid {
                ForEach(pieces, id: \.index) { piece in
                    TranscriptImageAttachment(piece: piece, grouped: true) {
                        box.open(.made(piece, in: box.actions.conversation), from: $0)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("\(pieces.count) pictures")
        case .voice(let piece, let transcript, let isOwn):
            TranscriptVoiceAttachment(piece: piece, conversation: box.actions.conversation, transcript: transcript, isOwn: isOwn)
        case .file(let piece) where piece.attachment.shape != nil && piece.picture != nil:
            TranscriptImageAttachment(piece: piece, alive: (box.actions.conversation, box.inSight)) {
                box.open(.made(piece, in: box.actions.conversation), from: $0)
            }
        case .file(let piece):
            Button { box.open(.made(piece, in: box.actions.conversation)) } label: {
                TranscriptFileChip(attachment: piece.attachment)
            }
            .buttonStyle(.plain)
        case .envelope(let content):
            DisclosureGroup("Delegated reply") {
                Text(content).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.footnote)
        case .view(let drawing, let message):
            TranscriptViewDrawing(drawing: drawing, message: message) { box.open(PhoneThing(.drawing(drawing, message))) }
        case .viewElsewhere(let title):
            Text(title + " \u{00B7} on your Mac")
                .font(.footnote).foregroundStyle(AlivePalette.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .unavailable(let cause):
            Text(cause)
                .font(.footnote).foregroundStyle(AlivePalette.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct TranscriptViewDrawing: View {
    let drawing: ViewDrawing
    let message: String
    let opens: (() -> Void)?
    @State private var session = FacePageSession()
    @Environment(\.openURL) private var openURL

    init(drawing: ViewDrawing, message: String, opens: (() -> Void)? = nil) {
        self.drawing = drawing
        self.message = message
        self.opens = opens
    }

    private var composer: ChatBox? {
        guard let box = PhoneRoom.shared.composer, box.isForShown, box.session == drawing.session else { return nil }
        return box
    }

    private var attachment: InHand? {
        guard let held = composer?.draft.inHand, held.page == drawing.page, held.message == message,
              held.drawingShowing == drawing.view.showing else { return nil }
        return held
    }

    private func ask(_ name: String) {
        guard let composer else { return }
        let held = InHand(.view, line: name, message: message, start: .init(block: TranscriptBlockID.view(drawing.view.showing)),
                          words: name, page: drawing.page, session: drawing.session)
        composer.hold(held)
        PhoneRoom.shared.ask(.compose)
        AccessibilityNotification.Announcement("Attached to question " + name).post()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
            HStack(alignment: .firstTextBaseline) {
                Text(drawing.view.title).font(.footnote.weight(.semibold)).lineLimit(1).accessibilityAddTraits(.isHeader)
                Spacer(minLength: NativeAgentSpacing.sm)
                Text("as of " + (drawing.ended ?? drawing.at).formatted(date: .abbreviated, time: .shortened)).font(.caption)
                if let opens { TranscriptOpenKey(opens: opens) }
            }
            .foregroundStyle(AlivePalette.secondary)
            if let line = FaceLineView(drawing.face, session: session) { line.font(.footnote).foregroundStyle(AlivePalette.secondary) }
            FaceView(face: drawing.face.bare(line: nil),
                     door: ReadOnlyFaceDoor(open: { link in
                         if case .url(let url)? = FaceLink(link) { openURL(url) }
                     }), session: session, filters: false)
                .environment(\.faceHoldsDocuments, false)
                .faceAction(\.drawingQuestion, composer == nil ? nil : ask)
                .environment(\.drawingAttachment, attachment)
            if let point = session.attention.heldPoint {
                let held = InHand(.view, line: point.line, message: message, start: .init(block: TranscriptBlockID.view(drawing.view.showing)),
                                  words: session.attention.holding, page: drawing.page, session: drawing.session)
                TranscriptReading(held: held.pointing(at: point))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: drawing, initial: true) { old, new in
            if old != new { session.attention.letGo() }
            session.attention.reading(new, hand: nil)
        }
    }
}

struct TranscriptOpenKey: View {
    let opens: () -> Void

    var body: some View {
        Button(action: opens) {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(AlivePalette.secondary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Open")
        .accessibilityHint("Fills the screen with it")
    }
}

private struct TranscriptImageAttachment: View {
    let piece: TranscriptPiece
    var grouped = false
    var alive: (conversation: String, inSight: Bool)? = nil
    let opens: (UIView?) -> Void
    @State private var anchor = PhoneThingAnchor()

    var body: some View {
        Button { opens(anchor.view) } label: { drawn }
            .buttonStyle(.plain)
            .overlay {
                if let alive, let shape = piece.attachment.shape, shape.moves {
                    TranscriptAliveView(thing: MadeThing(conversation: alive.conversation, message: piece.message, attachment: piece.attachment),
                                        source: piece.attachment.source, shape: shape, inSight: alive.inSight) { opens(anchor.view) }
                        .id(piece.attachment.file)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
            .accessibilityHint("Fills the screen with it")
            .frame(maxWidth: grouped ? nil : .infinity, alignment: .leading)
    }

    private var drawn: some View {
        Group {
            if let picture = piece.picture {
                Image(uiImage: picture)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 260, maxHeight: 260)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(AlivePalette.hairline, lineWidth: 0.8)
                    }
                    .background { PhoneThingAnchor.Holder(anchor: anchor) }
                    .accessibilityLabel(piece.attachment.name)
            } else {
                TranscriptFileChip(attachment: piece.attachment)
            }
        }
    }
}

private struct TranscriptVoiceAttachment: View {
    let piece: TranscriptPiece
    let conversation: String
    let transcript: String
    let isOwn: Bool

    var body: some View {
        let attachment = piece.attachment
        VoiceNoteBubble(id: attachment.id, transcript: transcript, isOwn: isOwn, speaker: iCloudSyncEngine.shared.agentDisplayName) {
            let recording = try await Task.detached(priority: .utility) {
                if let raw = attachment.base64, !raw.isEmpty {
                    return try MobileLocalStorage.retainRecording(MultimodalAttachment(
                        id: attachment.id, type: "audio", base64: raw, mime: attachment.mime ?? "audio/x-caf"))
                }
                return try MobileLocalStorage.recordingURL(id: attachment.id, mime: attachment.mime)
            }.value
            if !FileManager.default.fileExists(atPath: recording.path) {
                try await ConversationShelf.shared.bring(attachment.id, of: piece.message, in: conversation, to: recording, source: attachment.source)
            }
            return recording
        }
    }
}

private struct TranscriptFileChip: View {
    let attachment: ChatAttachmentSummary

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: attachment.type == "image" ? "photo.fill" : "doc.fill")
                .accessibilityHidden(true)
            Text(attachment.name)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .font(.footnote)
        .foregroundStyle(AlivePalette.text)
        .padding(.horizontal, NativeAgentSpacing.md)
        .frame(minHeight: 44)
        .background(AlivePalette.quietFill, in: Capsule())
        .contentShape(Capsule())
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
