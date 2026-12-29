import AppKit
import Foundation
import NativeAgentShared
import Observation
// Blueprint: | `HeldPicture.swift` | `HeldPicture`: the one owner of what this window last held, kept in its own files as it changes and drawn as the window opens, before the body is there, and written only by the window that has the seat: one behind an earlier window draws it and takes the words and the user's place up once that one has landed them and gone (`takeUp`): the window around the conversation, each conversation (`HeldConversation`), the pages the window's press made of them, each page and place's unsent words, the words on a line of their own; a conversation gone from the list takes its picture and leaves its words, and a picture that is damaged is not drawn |

@MainActor
final class HeldPicture {
    private static let conversationLimit = 24

    let files: HeldFiles?
    let readers = NSHashTable<TranscriptDocumentController>.weakObjects()
    private(set) var stands = false
    private(set) weak var model: AppModel?
    private(set) var listed: Set<String> = []
    private var shell: HeldShell?

    var conversations: [String: HeldConversation] = [:]
    let press = TranscriptPress<HeldRow>()
    let pages = HeldPages()
    var openPages: Set<String> = []
    var words: [String: HeldWords] = [:]
    var settledPlaces: Set<String>? = []
    private var others: Task<Void, Never>?
    var brought: Set<String> = []
    let drawn: HeldLine?
    private let unsent: HeldLine?
    private var editedReplies: Set<UUID> = []
    private var releasing: Set<String> = []
    private var holds = false
    private var ended = false

    init() {
        let root = ProcessInfo.processInfo.environment["NATIVEAGENT_FACE_DATA_ROOT"].flatMap { $0.isEmpty ? nil : $0 }
        files = root.map { HeldFiles(dataRoot: URL(fileURLWithPath: $0, isDirectory: true)) }
        drawn = files.map { HeldLine($0) }
        unsent = files.map { HeldLine($0) }
        unsent?.drained = { [weak self] in self?.releaseSaved() }
    }

    func open(in model: AppModel) {
        guard self.model == nil else { return }
        self.model = model
        guard let files else { return }
        if WindowSuccession.shared.seated { return takeUp() }
        if let here = drawShell(files, model) { model.standAhead(at: here.place, isNew: here.isNew) }
    }

    private func drawShell(_ files: HeldFiles, _ model: AppModel) -> (place: String, isNew: Bool)? {
        guard let held = files.read(HeldShell.self, at: files.paths.shell) else { return nil }
        var here: (place: String, isNew: Bool)?
        shell = held
        listed = Set(held.sessions.allIDs)
        var values = held.values
        if listed.contains(held.active) {
            let last = conversations[held.active] ?? hold(held.active, files.read(HeldConversation.Kept.self,
                                                                                at: files.paths.conversation(held.active)))
            if last.isHeld {
                values[.conversation(session: held.active)] = AnyFaceValue(
                    ConversationFace(session: held.active, state: .ready, contactName: last.contactName))
                here = (held.active, false)
            } else if held.sessions.emptyIDs.contains(held.active) { here = (held.active, false) }
        } else if UUID(uuidString: held.active) != nil { here = (held.active, true) }
        model.face.stand(values)
        stands = true
        return here
    }

    func takeUp() {
        guard let files, let model, !holds else { return }
        holds = true
        let here = drawShell(files, model)
        for reader in readers.allObjects { reader.takeUpPlace(from: files) }
        let place = here?.place ?? ""
        let unsent = files.words(in: place)
        if here == nil ? unsent?.isWaiting == true : here?.place != model.activeChatSessionId { model.standAhead(at: here?.place, isNew: here?.isNew == true) }
        if let unsent { bringBack([unsent], to: model) }
        settledPlaces = [place]
        others = Task { await bringBackOthers(than: place, to: model) }
        follow(model)
        if let nearest = shell?.nearest { Task { await readAhead(nearest) } }
        Task { await readPagesAhead() }
    }

    private func follow(_ model: AppModel) {
        let shells = Observations { [weak model] () -> HeldShell? in
            guard let model else { return nil }
            return HeldShell(model)
        }
        Task { [weak self] in
            for await next in shells {
                guard let self else { return }
                if let next { take(next) }
            }
        }
        followWords(model)
        Task { [weak self] in
            for await level in MemoryPressureSense.changes where level != .normal {
                guard let self else { return }
                makeRoom()
                await press.forgetSessions(except: [])
                DecodedImages.rest()
                ChatMarkdownTableParser.rest()
            }
        }
    }

    private func take(_ next: HeldShell) {
        guard !next.active.isEmpty else { return }
        if next != shell {
            if next.sessions != shell?.sessions { settle(next.sessions) }
            shell = next
            if let files { put(.value(next), at: files.paths.shell) }
        }
        moveBrought()
    }

    func moveBrought() {
        guard let model, let active = shell?.active, !active.isEmpty, !model.face.stands(.sessions), !brought.isEmpty else { return }
        for place in brought where place != active && !listed.contains(place) && model.chatPlaces[place] == nil {
            model.moveConversation(from: place, to: active)
        }
        brought = []
    }

    private func settle(_ list: SessionListFace) {
        let before = listed
        listed = Set(list.allIDs)
        let spoken = listed.subtracting(list.emptyIDs)
        for (session, held) in conversations where before.contains(session) && !spoken.contains(session) && !held.isRead {
            conversations[session] = nil
        }
        letPagesGo()
        guard let files else { return }
        put(.only(Set(spoken.map(WindowPicture.name)), newest: Self.conversationLimit), at: files.paths.conversations)
    }

    func hasPicture(_ session: String) -> Bool {
        listed.contains(session) && shell?.sessions.emptyIDs.contains(session) != true
    }

    func makeRoom() {
        trimPicture()
        guard let drawn, drawn.pending else { return }
        drawn.drained = { [weak self] in
            self?.drawn?.drained = nil
            self?.trimPicture()
        }
    }

    func put(_ change: HeldFiles.Change, at url: URL) {
        if holds, !ended { drawn?.put(change, at: url, snapshot: true) }
    }

    func putWords(_ change: HeldFiles.Change, at url: URL) {
        if holds, !ended { unsent?.put(change, at: url) }
    }

    var saveIssue: String? {
        let drafts = unsent?.failure
        guard let problem = drafts ?? drawn?.failure else { return nil }
        let what = drafts == nil ? "my window" : "your drafts"
        return "I couldn’t save " + what + "." + (problem == .full ? " Free up disk space." : "")
    }

    func saveAgain() {
        unsent?.write()
        drawn?.write()
    }

    func release(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        releasing.formUnion(ids)
        releaseFiles()
    }

    func editedReply(_ id: UUID, in place: String) {
        guard holds, !ended else { return }
        editedReplies.insert(id)
        keepWords(in: place)
        releaseSaved()
    }

    func releaseSaved() {
        guard unsent?.pending != true else { return }
        if settledPlaces == nil, let model {
            for id in editedReplies { model.letGoReply(id) }
            editedReplies.removeAll()
        }
        releaseFiles()
    }

    private func releaseFiles() {
        guard !releasing.isEmpty, unsent?.pending != true else { return }
        Task {
            guard unsent?.pending != true, let model else { return }
            let gone = releasing.subtracting(model.heldAttachments)
            releasing.removeAll()
            guard !gone.isEmpty else { return }
            do { try await model.client.act(.releaseAttachments(Array(gone))).checkedAcknowledgement() }
            catch { model.setFailureStatus(error, action: "release the attachment") }
        }
    }

    func end() async {
        await others?.value
        keepNow()
        await drawn?.landed()
        repeat { keepAllWords() } while await unsent?.landed() == true
        ended = true
    }

    func keepNow() {
        for reader in readers.allObjects where reader.isActive { reader.keepPlace() }
        for held in conversations.values where held.isRead { held.keep() }
        for page in openPages { keepPage(page) }
        keepAllWords()
    }

    private func keepAllWords() {
        guard let model else { return }
        for place in Self.places(in: model).union(words.keys) { keepWords(in: place) }
    }
}
