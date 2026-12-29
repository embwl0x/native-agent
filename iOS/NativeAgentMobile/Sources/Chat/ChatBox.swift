import Foundation
import NativeAgentShared
import Observation
// Blueprint: | `ChatBox.swift` | The draft on screen and the drafts still held by a choice: each belongs to one pairing and conversation, including a first draft waiting for its conversation |

@MainActor @Observable
final class ChatBox {
    static let most = 4

    struct Destination {
        let pairing: String?
        let session: String
        let draft: MobileChatDraft
        let generation: UInt64
    }

    private(set) var draft = MobileChatDraft()
    var session: String? { draft.session }
    private(set) var photos: [String: ChatPhotoPreview] = [:]
    private(set) var attachments: [MultimodalAttachment] = []
    var isFocused = false
    var picker: AttachmentPicker?
    var presented: AttachmentSource?
    @ObservationIgnored private let editors = NSMapTable<NSString, MobileChatDraft>.strongToWeakObjects()
    @ObservationIgnored let store = ChatStore.shared

    var isLoadingPhotos: Bool { draft.preparing == .photos || draft.preparing == .camera }
    var isPreparing: Bool { draft.preparing != nil }
    var hasDraft: Bool {
        !draft.isEmpty || draft.inHand != nil || !attachments.isEmpty || isPreparing
    }

    var ready: Bool { isForShown && !store.isSwitchingSession && !isPreparing }
    var canSend: Bool { store.currentPairing != nil && ready && (draft.hasText || !attachments.isEmpty) }

    var isForShown: Bool { session == store.queueSessionKey(store.selectedSessionID) }

    func destination() -> Destination? {
        guard isForShown, let session else { return nil }
        return Destination(pairing: store.currentPairing, session: session, draft: draft, generation: store.sessionSwitchGeneration)
    }

    func resolve(_ target: Destination) -> String? {
        guard target.pairing == store.currentPairing, let place = target.draft.session,
              target.session == place || target.session == ChatStore.nilQueueSessionKey,
              editors.object(forKey: place as NSString) === target.draft else {
            store.errorBanner = "I couldn’t add that because the original draft is gone."
            return nil
        }
        return place
    }

    func stillShowing(_ target: Destination) -> Bool {
        target.generation == store.sessionSwitchGeneration && target.draft === draft && isForShown && target.pairing == store.currentPairing
    }

    func restore() {
        let destination = store.queueSessionKey(store.selectedSessionID)
        guard session != destination else { return }
        draft.changed = nil
        let unbound = ChatStore.nilQueueSessionKey
        let first = session == unbound && MobileChatSelectionIntent.explicitlySelectedSessionID == nil
        if first || destination == store.mainConversation {
            if !first {
                draft = editors.object(forKey: unbound as NSString) ?? editors.object(forKey: destination as NSString) ?? MobileChatDraft()
            }
            editors.removeObject(forKey: unbound as NSString)
            store.moveDraft(from: unbound, to: destination)
        } else {
            draft = editors.object(forKey: destination as NSString) ?? MobileChatDraft()
        }
        draft.session = destination
        editors.setObject(draft, forKey: destination as NSString)
        reload()
    }

    func answer(_ ask: PhoneRoom.Ask, for target: Destination) {
        switch ask {
        case .about(let held): hold(held, for: target)
        case .attach: choose(.files, for: target)
        case .compose where stillShowing(target): isFocused = true
        case .talk where stillShowing(target): VoiceLine.shared.tap(from: self)
        case .stop where stillShowing(target): store.stop()
        case .compose, .talk, .stop:
            store.errorBanner = "I couldn’t do that because the conversation changed."
        }
    }

    func hold(_ held: InHand?) {
        guard let target = destination() else { return }
        hold(held, for: target)
    }

    private func hold(_ held: InHand?, for target: Destination) {
        edit(target) { $0.inHand = held }
        if held != nil, stillShowing(target) { isFocused = true }
    }

    func edit(_ target: Destination, adding prepared: [String: ChatPhotoPreview] = [:], files added: [MultimodalAttachment] = [],
              _ change: (inout ChatDraft) -> Void) {
        guard let place = resolve(target), !ChatSample.isOn else { return }
        var kept = store.draft(in: place) ?? ChatDraft(pairing: target.pairing ?? "", session: place, text: "", attachments: [], controls: .phone)
        change(&kept)
        store.put(kept)
        if draft === target.draft { reload(adding: prepared, files: added) }
    }

    func remove(_ id: String) {
        guard let target = destination() else { return }
        edit(target) { $0.attachments.removeAll { $0.id == id } }
    }

    private var visible: ChatDraft? {
        guard !ChatSample.isOn, ready, let session else { return nil }
        return ChatDraft(pairing: store.currentPairing ?? "", session: session, text: draft.text,
                         attachments: store.draft(in: session)?.attachments ?? [], controls: .phone, inHand: draft.inHand)
    }

    func lift(for id: UUID, replyingTo reply: InHand?) {
        guard var visible else { return }
        if let reply { visible.inHand = reply }
        guard !visible.isEmpty else { return }
        store.speakingDrafts.append((id, visible))
        clear()
    }

    func send(using client: PairedMacClient, viewpoint: MessageViewpoint?) -> Bool {
        guard canSend, let visible, case .accepted = store.submit(visible, client: client, viewpoint: viewpoint) else { return false }
        clear()
        return true
    }

    private func clear() {
        guard let session else { return }
        store.clearDraft(in: session)
        editors.removeObject(forKey: session as NSString)
        draft.changed = nil
        draft = MobileChatDraft()
        restore()
    }

    func empty() {
        editors.removeAllObjects()
        draft.changed = nil
        draft = MobileChatDraft()
        photos = [:]
        attachments = []
    }

    func reload(adding prepared: [String: ChatPhotoPreview] = [:], files added: [MultimodalAttachment] = []) {
        guard !ChatSample.isOn else { return }
        guard let session else { return restore() }
        let kept = store.draft(in: session)
        draft.changed = nil
        draft.put(kept?.text ?? "")
        draft.inHand = kept?.inHand
        draft.changed = { [store, controls = ChatRuntimeControls.phone] text in store.keepDraft(text, controls: controls, session: session) }
        let documents = Set(added.map(\.id))
        var previews: [String: ChatPhotoPreview] = [:]
        for attachment in kept?.attachments ?? [] where attachment.type == "image" {
            let id = attachment.id
            if let photo = photos[id] ?? prepared[id] {
                previews[id] = photo
            } else if !documents.contains(id), !attachments.contains(where: { $0.id == id }) {
                Task { [weak self] in
                    let thumbnail = await Task.detached(priority: .userInitiated) {
                        (try? OutgoingAttachments.data(attachment)).flatMap { MobileChatAttachmentPreparation.thumbnail(from: $0, maxDimension: 240) }
                    }.value
                    guard let self, let thumbnail, self.attachments.contains(where: { $0.id == id }) else { return }
                    self.photos[id] = ChatPhotoPreview(thumbnail: thumbnail)
                }
            }
        }
        photos = previews
        attachments = kept?.attachments.map(\.withoutBytes) ?? []
    }
}

@MainActor @Observable
final class FirstQuestion {
    static let shared = FirstQuestion()
    private(set) var saved: ChatDraft?

    func committed(_ drafts: [ChatDraft]) {
        guard saved != nil || ChatStore.shared.currentPairing == nil else { return }
        let question = drafts.first { $0.pairing.isEmpty && $0.session == ChatStore.nilQueueSessionKey }
        if saved != question { saved = question }
    }
}
