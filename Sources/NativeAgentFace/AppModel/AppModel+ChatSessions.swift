import Foundation
import OSLog
import Observation
import NativeAgentShared
// Blueprint: | `AppModel+ChatSessions.swift` | Local drafts with attachments held from the moment they arrive, one submission per session, each sent message shown from Enter until its conversation carries it or the body refuses it, a conversation spoken in from here never the empty room until the body refuses every send in it before accepting one or counts its messages, and a cleared conversation's marks and unsent bubbles from before the clear forgotten, body-confirmed selection and composer compare-and-set calls |

@MainActor
extension AppModel {
    func composerDraft(for sessionId: String) -> ChatComposerDraft {
        if let draft = chatComposerDrafts[sessionId] { return draft }
        let draft = ChatComposerDraft(sessionId: sessionId)
        chatComposerDrafts[sessionId] = draft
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

    func chatDraft(for sessionId: String) -> String { composerDraft(for: sessionId).text }

    func holdChatAttachment(name: String, mimeType: String, in session: String) -> String {
        let id = UUID().uuidString
        chatPendingAttachments[session, default: []].append(
            FaceAttachment(id: id, name: name, mimeType: mimeType, byteCount: 0, resource: nil, bytes: nil))
        return id
    }

    @discardableResult
    func settleChatAttachment(_ id: String, as ready: FaceAttachment) -> Bool {
        for (session, held) in chatPendingAttachments {
            guard let index = held.firstIndex(where: { $0.id == id }) else { continue }
            chatPendingAttachments[session]?[index] = ready
            return true
        }
        return false
    }

    func failChatAttachment(_ id: String, because reason: String) {
        guard chatPendingAttachments.values.contains(where: { $0.contains { $0.id == id } }) else { return }
        chatAttachmentFailures[id] = reason
    }

    func beginChatSubmission(_ session: String) -> Bool { chatSubmittingSessions.insert(session).inserted }
    func endChatSubmission(_ session: String) { chatSubmittingSessions.remove(session) }

    func sendComposer(_ submitted: ComposerSnapshot, text: String, refused: @escaping @MainActor (String) -> Void) {
        let session = submitted.session
        if session == activeChatSessionId { WorkPaneState.shared.endPreviewChoice() }
        _ = clearFaceAcceptedComposer(.init(submitted))
        let messageID = UUID().uuidString
        let submittedAt = Date()
        chatSent[session, default: []].append(SendRequest(session: session, text: text, attachments: submitted.attachments,
                                                          expectedSelection: nil, options: FaceSendOptions(hideUserBubble: false),
                                                          messageID: messageID, submittedAt: submittedAt))
        chatSpoken[session] = submittedAt
        let earlier = chatSendTails[session]?.task
        let id = UUID()
        chatSubmittingSessions.insert(session)
        chatSendTails[session] = (id, Task { @MainActor in
            await earlier?.value
            let acceptance = await startChatTurnForSession(text, attachments: submitted.attachments, sessionId: session, messageID: messageID)
            if chatSendTails[session]?.id == id {
                chatSendTails[session] = nil
                chatSubmittingSessions.remove(session)
            }
            guard case .rejected(let message) = acceptance else {
                if chatSpoken[session] != nil { chatAccepted[session] = submittedAt }
                return
            }
            chatSent[session]?.removeAll { $0.messageID == messageID }
            if chatAccepted[session] == nil, chatSent[session]?.isEmpty != false { chatSpoken[session] = nil }
            let now = readFaceComposer(session: session)
            composerDraft(for: session).edit(now.text.isEmpty ? submitted.text : submitted.text + "\n" + now.text)
            let kept = Set(now.attachments.map(\.id))
            chatPendingAttachments[session] = submitted.attachments.filter { !kept.contains($0.id) } + now.attachments
            refused(message)
        })
    }

    func hearSessionCounts() {
        let feed = client.face
        let lists = Observations { feed.slot(.sessions).value(as: SessionListFace.self) }
        Task { [weak self] in
            for await list in lists {
                guard let self else { return }
                if let list { sessionsCounted(list) }
            }
        }
    }

    private func sessionsCounted(_ list: SessionListFace) {
        let now = Date()
        let empty = Set(list.emptyIDs)
        let counted = Set(list.allIDs).subtracting(empty).subtracting(list.uncountedIDs)
        for (session, at) in chatLastCounted where empty.contains(session) {
            forgetSpoken(session, before: at)
            chatLastCounted[session] = nil
        }
        for session in counted {
            chatLastCounted[session] = now
            if chatSpoken[session] != nil { chatSpoken[session] = nil; chatAccepted[session] = nil }
        }
    }

    func forgetSpoken(_ session: String, before cutoff: Date) {
        if let sent = chatSent[session] {
            let kept = sent.filter { ($0.submittedAt ?? .distantPast) >= cutoff }
            if kept != sent { chatSent[session] = kept.isEmpty ? nil : kept }
        }
        if let at = chatSpoken[session], at < cutoff { chatSpoken[session] = nil }
        if let at = chatAccepted[session], at < cutoff { chatAccepted[session] = nil }
    }

    @discardableResult
    func requestSkillBuild(starter: String = "Create a skill from this conversation: ") -> SkillBuildRequestPresentation.DraftOutcome {
        let session = activeChatSessionId
        let outcome = SkillBuildRequestPresentation.build(activeSessionID: session, existingDraft: chatDraft(for: session))
        if case .draftPrepared = outcome { injectChatDraft(starter, sessionId: session) }
        NotificationCenter.default.post(SkillBuildRequest(starter: starter))
        return outcome
    }

    private func moveUnassignedDraft(to session: String) {
        guard !session.isEmpty else { return }
        if let source = chatComposerDrafts[""], !source.text.isEmpty {
            if chatComposerDrafts[session]?.dictating != true, chatComposerDrafts[session]?.text.isEmpty ?? true {
                source.adopt(session: session)
                chatComposerDrafts[session] = source
                chatComposerDrafts[""] = nil
            } else {
                systemToasts.push(error: "An earlier unsent draft is kept separately. Start a new chat to move it into an empty composer.")
                return
            }
        }
        if let attachments = chatPendingAttachments.removeValue(forKey: ""), !attachments.isEmpty {
            chatPendingAttachments[session, default: []].append(contentsOf: attachments)
        }
    }

    func loadChatState() async {
        guard activeChatSessionId.isEmpty else { await refreshChatFace(.session(activeChatSessionId)); return }
        let generation = chatSelectionGeneration
        chatRestoreIssue = nil
        do {
            let session = try acceptedConversation(await chatAct(.restoreConversation))
            guard chatSelectionGeneration == generation, activeChatSessionId.isEmpty else { return }
            chatSelection.write { commitChatSessionSelection(session) }
        } catch {
            guard !Task.isCancelled, chatSelectionGeneration == generation, activeChatSessionId.isEmpty else { return }
            chatRestoreIssue = error.localizedDescription
            setFailureStatus(error, action: "restore the conversation")
        }
    }

    func selectChatSession(id: String, from file: String = #fileID, line: Int = #line) async {
        await selectChatSession(id: id, userInitiated: true, from: file, line: line)
    }

    @discardableResult
    func selectChatSession(id: String, userInitiated: Bool, from file: String = #fileID, line: Int = #line) async -> Bool {
        Logger(subsystem: "NativeAgent", category: "ChatSelection").notice(
            "select \(id, privacy: .public) from \(file, privacy: .public):\(line) user=\(userInitiated)")
        chatSelectionGeneration = UUID()
        let read: Result<Void, Error> = await chatSelection.read({
            do {
                let reply = try await chatAct(.selectConversation(session: id, userInitiated: userInitiated))
                guard case .accepted(let selected, _, _) = reply, selected == id else {
                    throw chatProtocolFailure("the selected conversation identity.")
                }
                return .success(())
            } catch { return .failure(error) }
        }, publish: { read in
            if case .success = read { commitChatSessionSelection(id) }
        })
        if case .failure(let error) = read {
            setFailureStatus(error, action: "open your conversation")
            systemToasts.push(error: statusText)
            return false
        }
        return activeChatSessionId == id
    }

    func commitChatSessionSelection(_ requestedId: String) {
        if requestedId != activeChatSessionId {
            WorkPaneState.shared.endPreviewChoice()
            FaceFollows.shared.endChoice()
        }
        activeChatSessionId = requestedId
        chatRestoreIssue = nil
        moveUnassignedDraft(to: requestedId)
    }

    func newChatSession() async {
        do { _ = try await createFaceConversation() }
        catch { setFailureStatus(error, action: "start a new chat"); systemToasts.push(error: statusText) }
    }

    func createFaceConversation(beforeSelection: () -> Void = {}) async throws -> String {
        chatSelectionGeneration = UUID()
        let generation = chatSelectionGeneration
        let reply = try await chatAct(.createConversation)
        let session = try acceptedConversation(reply)
        guard chatSelectionGeneration == generation else {
            throw WireFailure(code: "conversation_selection_changed", message: "The conversation was created, but the selection changed.",
                cause: "The new conversation is in the list. The current selection and its draft were preserved.", effects: .known)
        }
        beforeSelection()
        chatSelection.write { commitChatSessionSelection(session) }
        return session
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
        if activeChatSessionId.isEmpty { session = try await createFaceConversation() }
        else { session = activeChatSessionId }
        try Task.checkCancellation()
        let before = readFaceComposer(session: session)
        guard before.text.isEmpty else {
            throw PartCallError(code: "composer_draft_occupied", message: "Chat is open; the user's existing draft and attachments were preserved.")
        }
        return editFaceComposer(.init(session: session, text: text, attachments: before.attachments,
            expectedRevision: before.revision, expectedEditedAt: before.editedAt, existingAttachmentIDs: before.attachments.map(\.id)))
    }

    func renameChatSession(id sessionId: String, title: String) async {
        let result = await performChatMutation(.renameConversation(session: sessionId, title: title), success: "Chat renamed")
        if !result.succeeded { systemToasts.push(error: statusText) }
    }

    func readFaceComposer(session: String) -> ComposerSnapshot {
        let draft = composerDraft(for: session)
        return ComposerSnapshot(session: session, text: draft.text, revision: draft.manualEditRevision,
                                editedAt: draft.editedAt, attachments: chatPendingAttachments[session] ?? [])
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
        if before.attachments != attachments { chatPendingAttachments[request.session] = attachments }
        return ComposerEditResult(disposition: .applied, snapshot: readFaceComposer(session: request.session))
    }

    func clearFaceAcceptedComposer(_ request: ComposerAcceptedEdit) -> ComposerEditResult {
        let before = readFaceComposer(session: request.session)
        let textMatches = request.matchesText(in: before)
        if textMatches, !before.text.isEmpty { composerDraft(for: request.session).edit("") }
        let acceptedIDs = Set(request.attachmentIDs)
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
