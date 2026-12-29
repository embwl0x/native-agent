import AppKit
import Foundation
import Observation
import NativeAgentShared
// Blueprint: | `AppModel+ChatSessions.swift` | Local drafts with attachments held from the moment they arrive, a failed or gone one remembered only while something holds it and replaced by its own name attached again, a conversation spoken in from here never the empty room until nothing sent stands in it or the body counts its messages, and a cleared conversation's marks and sent bubbles from before the clear forgotten, and composer compare-and-set calls |

struct ComposerSubmission {
    var snapshot: ComposerSnapshot
    let clips: [String: DictatedSpan]
    let offer: DraftOffer?
    let cardShown: String?
    let viewpoint: MessageViewpoint?
}

@MainActor
extension AppModel {
    subscript(draftIn place: String) -> ChatComposerDraft? {
        get {
            access(keyPath: \.[draftIn: place])
            return chatComposerDrafts[place]
        }
        set {
            withMutation(keyPath: \.[draftIn: place]) { chatComposerDrafts[place] = newValue }
        }
    }

    func composerDraft(for sessionId: String) -> ChatComposerDraft {
        if let draft = chatComposerDrafts[sessionId] { return draft }
        let draft = ChatComposerDraft(sessionId: sessionId)
        draft.wordsChanged = { [weak writing, weak picture] in
            writing?.changed($0)
            picture?.keepWords(in: $0.sessionId)
        }
        self[draftIn: sessionId] = draft
        return draft
    }

    func clearChatDraftAfterSend(_ sent: String, sessionId: String, editedAt: Date) {
        let draft = composerDraft(for: sessionId)
        if draft.text == sent, draft.editedAt == editedAt { draft.edit("") }
    }

    func injectChatDraft(_ text: String, sessionId: String) {
        let draft = composerDraft(for: sessionId)
        if draft.text.isEmpty { draft.edit(text) }
    }

    func holdChatAttachment(name: String, mimeType: String, in session: String) -> String {
        if let gone = chatPendingAttachments[session]?.first(where: { $0.name == name && chatAttachmentFailures[$0.id] != nil }) {
            chatAttachmentFailures[gone.id] = nil
            return gone.id
        }
        let id = UUID().uuidString
        chatPendingAttachments[session, default: []].append(
            FaceAttachment(id: id, name: name, mimeType: mimeType, byteCount: 0, resource: nil, bytes: nil))
        return id
    }

    func settleChatAttachment(_ id: String, as ready: FaceAttachment) {
        for (session, held) in chatPendingAttachments {
            guard let index = held.firstIndex(where: { $0.id == id }) else { continue }
            chatPendingAttachments[session]?[index] = ready
            picture.keepWords(in: session)
            return
        }
        for (session, sent) in chatSent {
            for (position, message) in sent.enumerated() {
                guard let index = message.attachments.firstIndex(where: { $0.id == id }) else { continue }
                chatSent[session]?[position].attachments[index] = ready
                picture.keepWords(in: session)
                return
            }
        }
        if ready.local != nil { picture.release([id]) }
    }

    func failChatAttachment(_ id: String, because reason: String) {
        if heldAttachments.contains(id) { chatAttachmentFailures[id] = reason }
    }

    func discardAttachment(_ id: String, in session: String) {
        chatComposerDrafts[session]?.releaseSpokenWords([id])
        chatPendingAttachments[session]?.removeAll { $0.id == id }
        releaseAttachmentFailures()
    }

    func releaseAttachmentFailures() {
        guard !chatAttachmentFailures.isEmpty else { return }
        let held = heldAttachments
        chatAttachmentFailures = chatAttachmentFailures.filter { held.contains($0.key) }
    }

    var heldAttachments: Set<String> {
        var held = Set(chatPendingAttachments.values.joined().lazy.map(\.id))
        for message in chatSent.values.joined() { held.formUnion(message.attachments.lazy.map(\.id)) }
        for capture in chatCapturing.values { held.formUnion(capture.snapshot.attachments.lazy.map(\.id)) }
        return held
    }

    func hearSessionCounts() {
        let feed = client.face
        let lists = Observations { feed.slot(.sessions).value(as: SessionListFace.self) }
        Task { [weak self] in
            for await list in lists {
                guard let self else { return }
                if let list { sessionsCounted(list); startedConversationsListed(list) }
            }
        }
    }

    private func sessionsCounted(_ list: SessionListFace) {
        let now = Date()
        let empty = Set(list.emptyIDs)
        let counted = Set(list.allIDs).subtracting(empty).subtracting(list.uncountedIDs)
        for (session, at) in chatLastCounted where empty.contains(session) {
            let pending = chatSent[session]?.lazy.filter { $0.standing == .sending }.map(\.submittedAt).min()
            forgetSpoken(session, before: min(at, pending ?? at))
            chatLastCounted[session] = nil
        }
        for session in counted {
            chatLastCounted[session] = now
            if chatSpoken[session] != nil { chatSpoken[session] = nil; chatAccepted[session] = nil }
        }
    }

    func forgetSpoken(_ session: String, before cutoff: Date) {
        if let sent = chatSent[session] {
            let kept = sent.filter { $0.submittedAt >= cutoff }
            if kept.count != sent.count {
                chatSent[session] = kept.isEmpty ? nil : kept
                for message in sent where message.submittedAt < cutoff { chatSentAfter.removeValue(forKey: message.id) }
                releaseAttachmentFailures()
            }
        }
        if let at = chatSpoken[session], at < cutoff { chatSpoken[session] = nil }
        if let at = chatAccepted[session], at < cutoff { chatAccepted[session] = nil }
        if chatSpoken[session] == nil, let last = chatSent[session]?.last(where: { $0.isShown }) {
            chatSpoken[session] = last.submittedAt
        }
    }

    @discardableResult
    func requestSkillBuild(starter: String = "Create a skill from this conversation: ") -> SkillBuildRequestPresentation.DraftOutcome {
        let session = activeChatSessionId
        let outcome = SkillBuildRequestPresentation.build(activeSessionID: session, existingDraft: chatComposerDrafts[session]?.text ?? "")
        if case .draftPrepared = outcome { injectChatDraft(starter, sessionId: session) }
        NotificationCenter.default.post(SkillBuildRequest(starter: starter))
        return outcome
    }

    func prepareChatDraft(_ text: String) async throws -> ComposerEditResult {
        try Task.checkCancellation()
        guard !text.isEmpty else {
            throw PartCallError(code: "draft_text_required", message: "No words were supplied for the chat draft.")
        }
        _ = try ApplicationLifetime.shared.sceneReport()
        let navigation = try await ApplicationLifetime.shared.navigate(.init(
            destination: .init(page: "chat", item: nil, session: nil, message: nil), policy: .foreground))
        guard case .navigation(let receipt) = navigation, receipt.disposition == .mounted else {
            throw PartCallError(code: "composer_unmounted", message: "The Chat scene did not confirm its presentation. No draft was changed.")
        }
        let session: String
        if activeChatSessionId.isEmpty { session = try await startConversation().value }
        else { session = activeChatSessionId }
        try Task.checkCancellation()
        let before = readFaceComposer(session: session)
        guard before.text.isEmpty else {
            throw PartCallError(code: "composer_draft_occupied", message: "Chat is open; the user's existing draft and attachments were preserved.")
        }
        return editFaceComposer(.init(session: session, text: text, attachments: before.attachments,
            expectedRevision: before.revision, expectedEditedAt: before.editedAt, existingAttachmentIDs: before.attachments.map(\.id)))
    }

    func sentFrom(_ session: String) -> MessageViewpoint? {
        TranscriptTextView.standing(in: NSApp.keyWindow, for: session)?.sentFromHere
    }

    func submission(in session: String) -> ComposerSubmission {
        submission(in: session, viewpoint: sentFrom(session))
    }

    func submission(in session: String, viewpoint: MessageViewpoint?) -> ComposerSubmission {
        let draft = composerDraft(for: session)
        return ComposerSubmission(snapshot: readFaceComposer(session: session), clips: draft.clips, offer: draft.untouchedOffer, cardShown: writing.named[session]?.line,
                                  viewpoint: viewpoint)
    }

    func capturing(in session: String) -> Bool { chatCapturing.values.contains { $0.snapshot.session == session } }

    func readFaceComposer(session: String) -> ComposerSnapshot {
        let draft = composerDraft(for: session)
        return ComposerSnapshot(session: session, text: draft.text, revision: draft.manualEditRevision,
                                editedAt: draft.editedAt, attachments: draft.withSpokenWords(chatPendingAttachments[session] ?? []))
    }

    func editFaceComposer(_ request: ComposerEditRequest) -> ComposerEditResult {
        let before = readFaceComposer(session: request.session)
        guard before.revision == request.expectedRevision, before.editedAt == request.expectedEditedAt,
              before.attachments.map(\.id) == request.existingAttachmentIDs else {
            return ComposerEditResult(disposition: .conflict, snapshot: before)
        }
        if before.text != request.text { composerDraft(for: request.session).edit(request.text) }
        let attachments = request.attachments.compactMap { asked in
            asked.isPreparing ? before.attachments.first { $0.id == asked.id } : asked
        }
        if before.attachments != attachments {
            let removed = Set(before.attachments.map(\.id)).subtracting(attachments.map(\.id))
            chatComposerDrafts[request.session]?.releaseSpokenWords(removed)
            chatPendingAttachments[request.session] = attachments
            releaseAttachmentFailures()
        }
        return ComposerEditResult(disposition: .applied, snapshot: readFaceComposer(session: request.session))
    }

    func clearFaceAcceptedComposer(_ request: ComposerAcceptedEdit) -> ComposerEditResult {
        let before = readFaceComposer(session: request.session)
        let textMatches = request.matchesText(in: before)
        if textMatches, !before.text.isEmpty { composerDraft(for: request.session).edit("") }
        let acceptedIDs = Set(request.attachmentIDs)
        composerDraft(for: request.session).releaseSpokenWords(acceptedIDs)
        let remaining = before.attachments.filter { !acceptedIDs.contains($0.id) }
        if remaining.count != before.attachments.count {
            chatPendingAttachments[request.session] = remaining
        }
        let unchanged = textMatches && before.attachments.map(\.id) == request.attachmentIDs
        return ComposerEditResult(disposition: unchanged ? .applied : .conflict, snapshot: readFaceComposer(session: request.session))
    }
}

extension ComposerAcceptedEdit {
    func matchesText(in snapshot: ComposerSnapshot) -> Bool {
        guard let editedAt else { return false }
        return revision == snapshot.revision && text == snapshot.text && editedAt == snapshot.editedAt
    }
}
