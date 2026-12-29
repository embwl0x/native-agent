import Foundation
import NativeAgentShared
import Observation
// Blueprint: | `HeldPicture+Words.swift` | `HeldWords`: what the user wrote in one place and has not sent, with its files, what they held and the messages not known to have gone, and the pages following an accepted message to its ending; kept as it changes, brought back as the window opens: the open place's with the first frame, the others' read off the main thread, those with a message on its way first, a place already written in by then keeping what the user has there and its older words set aside; a message on its way sent again under its own id, as it was sent, so it goes once, and a command or a contact's said to be unknown, unless it had waited here untold; a place that was waiting to be made says so (`awaiting`), and only its words move to the open conversation; a file that is gone keeps its name where it was |

struct HeldWords: Codable, Equatable, Sendable {
    var place: String
    var text = ""
    var clips: [String: DictatedSpan] = [:]
    var attachments: [FaceAttachment] = []
    var inHand: InHand?
    var sent: [SentMessage] = []
    var offer: DraftOffer?
    var opened: PartFace.Opened?
    var following: [String: AskBarSent]?
    var awaiting: Bool?

    var carried: [FaceAttachment] { attachments + sent.flatMap(\.attachments) }
    var isWaiting: Bool { sent.contains { $0.standing == .sending } }
    var isEmpty: Bool { !ChatTranscriptPresentation.hasVisibleText(text) && attachments.isEmpty && inHand == nil && sent.isEmpty && following?.isEmpty != false }

    var bare: HeldWords {
        files { attachment in
            var bare = attachment
            bare.bytes = nil
            return bare
        }
    }

    func files(_ change: (FaceAttachment) -> FaceAttachment) -> HeldWords {
        var next = self
        next.attachments = attachments.map(change)
        for index in next.sent.indices { next.sent[index].attachments = next.sent[index].attachments.map(change) }
        return next
    }
}

extension HeldFiles {
    private static let wordsName = "words.json"

    func wordsFile(in place: String) -> URL { paths.words(in: place).appendingPathComponent(Self.wordsName) }
    func file(_ attachment: String, in place: String) -> URL { paths.words(in: place).appendingPathComponent(WindowPicture.name(attachment)) }

    func words(in place: String) -> HeldWords? { words(at: paths.words(in: place)) }

    @concurrent func words(besides place: String) async -> [HeldWords] {
        let here = WindowPicture.name(place)
        let found = children(of: paths.words).filter { $0.lastPathComponent != here }.compactMap(words(at:))
        return found.filter(\.isWaiting) + found.filter { !$0.isWaiting }
    }

    private func words(at folder: URL) -> HeldWords? {
        guard let held = read(HeldWords.self, at: folder.appendingPathComponent(Self.wordsName)) else { return nil }
        var whole = held.files { attachment in
            guard attachment.local == nil, attachment.resource == nil else { return attachment }
            var ready = attachment
            ready.bytes = try? Data(contentsOf: file(attachment.id, in: held.place), options: .mappedIfSafe)
            return ready
        }
        for index in whole.sent.indices where whole.sent[index].standing == .sending {
            guard let gone = whole.sent[index].attachments.first(where: \.isPreparing) else { continue }
            whole.sent[index].standing = .refused("This window closed before I heard back. " + gone.askedBack)
        }
        return whole
    }
}

extension HeldPicture {
    static func places(in model: AppModel) -> Set<String> {
        Set(model.chatComposerDrafts.keys).union(model.chatPendingAttachments.keys).union(model.chatSent.keys).union(model.chatPlaces.keys)
            .union(model.askBar.values.map(\.session))
    }

    func followWords(_ model: AppModel) {
        let changes = Observations { [weak model] () -> Set<String> in
            guard let model else { return [] }
            return Self.places(in: model)
        }
        Task { [weak self] in
            for await places in changes {
                guard let self else { return }
                for place in places.union(words.keys) { keepWords(in: place) }
            }
        }
    }

    func keepWords(in place: String) {
        guard let files, let model, settledPlaces?.contains(place) != false else { return }
        let draft = model.chatComposerDrafts[place]
        var whole = HeldWords(place: place, text: draft?.text ?? "", clips: draft?.clips ?? [:])
        whole.offer = draft?.untouchedOffer
        whole.opened = model.askDrafts[place]
        whole.attachments = model.chatPendingAttachments[place] ?? []
        whole.sent = (model.chatSent[place] ?? []).compactMap { Self.owing($0) }
        let following = model.askBar.filter { $0.value.session == place && $0.value.accepted && $0.value.end == nil }
        if !following.isEmpty { whole.following = following }
        if model.hands.holds(place), let thing = model.hands[place].thing, thing.asked == nil { whole.inHand = thing }
        let waits = model.chatPlaces[place].map { $0.started && $0.standing != .accepted } ?? (words[place]?.awaiting == true && !listed.contains(place))
        if waits { whole.awaiting = true }
        let next = whole.bare
        guard next != words[place] else { return }
        let before = words[place]?.carried ?? [], after = next.carried
        var gone: Set<String> = [], dropped: Set<String> = []
        defer { release(dropped) }
        if before != after {
            let retained = Set(after.map(\.id))
            for old in before where !retained.contains(old.id) {
                gone.insert(old.id)
                if old.local != nil { dropped.insert(old.id) }
            }
            for (attachment, bare) in zip(whole.carried, after) where !before.contains(bare) {
                if let bytes = attachment.bytes { putWords(.bytes(bytes), at: files.file(attachment.id, in: place)) }
            }
        }
        if next.isEmpty {
            if words.removeValue(forKey: place) != nil { putWords(.gone, at: files.paths.words(in: place)) }
            return
        }
        words[place] = next
        putWords(.value(next), at: files.wordsFile(in: place))
        for id in gone { putWords(.gone, at: files.file(id, in: place)) }
    }

    func bringBackOthers(than place: String, to model: AppModel) async {
        guard let files else { return }
        bringBack(await files.words(besides: place), to: model)
        settledPlaces = nil
        for place in Self.places(in: model).union(words.keys) { keepWords(in: place) }
        moveBrought()
        releaseSaved()
    }

    func bringBack(_ unsent: [HeldWords], to model: AppModel) {
        for held in unsent where !held.isEmpty {
            words[held.place] = held.bare
            if held.place.isEmpty || held.awaiting == true { brought.insert(held.place) }
            for gone in held.carried where gone.isPreparing { model.chatAttachmentFailures[gone.id] = "This file is gone" }
            if let opened = held.opened, !model.isWriting(in: held.place) { model.askDrafts[held.place] = opened }
            var sent = held.sent
            if model.isWriting(in: held.place) {
                if ChatTranscriptPresentation.hasVisibleText(held.text) || !held.attachments.isEmpty {
                    sent.append(SentMessage(text: held.text, attachments: held.attachments, clips: held.clips,
                                            route: AppModel.route(to: held.place), inHand: held.inHand, offer: held.offer, standing: .aside))
                }
            } else {
                if !held.text.isEmpty || held.offer != nil { model.composerDraft(for: held.place).take(held.text, clips: held.clips, offer: held.offer, restoring: true) }
                if !held.attachments.isEmpty { model.chatPendingAttachments[held.place] = held.attachments }
                if let thing = held.inHand { model.hands[held.place].take(thing) }
            }
            if !sent.isEmpty { model.resumeSent(sent, in: held.place) }
            if let following = held.following { model.resumeFollowing(following, in: held.place) }
        }
    }

    private static func owing(_ message: SentMessage) -> SentMessage? {
        guard message.bannerID == nil else { return nil }
        var owing = message
        switch (message.standing, message.route) {
        case (.accepted, _): return nil
        case (.sending, .contact) where message.waits == true: break
        case (.sending, .contact), (.sending, .command): owing.standing = .refused("I can’t tell whether this went. This window closed before I heard back.")
        case (.sending, .conversation), (.refused, _), (.aside, _): break
        }
        return owing
    }
}
