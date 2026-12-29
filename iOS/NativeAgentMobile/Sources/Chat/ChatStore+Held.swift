import Foundation
import NativeAgentShared
// Blueprint: | `ChatStore+Held.swift` | Reading the saved chat, as often as it takes, and writing it: everything changed in one step goes to disk in one write |

extension ChatStore {
    private var held: ChatHeld {
        var spoken = unsentSpeech, apart: [ChatDraft] = []
        for speaking in speakingDrafts {
            if let index = spoken.firstIndex(where: { $0.id == speaking.id && $0.draft == nil }) { spoken[index].draft = speaking.draft }
            else { apart.append(speaking.draft) }
        }
        return ChatHeld(outgoing: outgoing, unsentSpeech: spoken, drafts: apart + drafts,
                        releasedIDs: releasedIDs, importedShares: importedShares, readingMarks: readingMarks)
    }

    var chatMutationRefusal: String? {
        isRestored ? nil : restorationFailure ?? "Your saved messages are still loading."
    }

    @discardableResult
    func admitChatMutation() -> Bool {
        guard let refusal = chatMutationRefusal else { return true }
        if restorationTask == nil { errorBanner = refusal }
        return false
    }

    func heldChanged() {
        guard isRestored, !installingHeld, !heldSaveScheduled else { return }
        heldSaveScheduled = true
        Task { [weak self] in
            guard let self, heldSaveScheduled else { return }
            await saveChat()
        }
    }

    func checkpoint() async throws {
        guard admitChatMutation() else { throw DeviceSyncError.underlying(message: chatMutationRefusal ?? "Your saved messages are still loading.") }
        heldSaveScheduled = false
        let snapshot = held
        do {
            if snapshot.outgoing.contains(where: { $0.withdrawal == .saving }) {
                try await BackgroundTime.hold("NativeAgent saving Stop or Remove") { install(try await heldFile.commit(snapshot)) }
            } else { install(try await heldFile.commit(snapshot)) }
        } catch {
            for row in snapshot.outgoing where row.withdrawal != nil {
                guard let current = outgoingSend(row.id), current.receipt === row.receipt, current.withdrawal == .saving else { continue }
                installingHeld = true
                updateOutgoing(row.id) { $0.withdrawal = .failed }
                installingHeld = false
            }
            throw error
        }
        FirstQuestion.shared.committed(snapshot.drafts)
    }

    private func install(_ saved: ChatHeld) {
        installingHeld = true
        let files = Set(saved.attachments.lazy.filter { !$0.base64.isEmpty }.map(\.id))
        func release(_ attachments: inout [MultimodalAttachment]) {
            for i in attachments.indices where files.contains(attachments[i].id) && !attachments[i].base64.isEmpty {
                attachments[i].base64 = ""
            }
        }
        if !files.isEmpty {
            for i in drafts.indices { release(&drafts[i].attachments) }
            for i in speakingDrafts.indices { release(&speakingDrafts[i].draft.attachments) }
            for i in unsentSpeech.indices {
                guard var draft = unsentSpeech[i].draft, draft.attachments.contains(where: { !$0.base64.isEmpty && files.contains($0.id) }) else { continue }
                release(&draft.attachments)
                unsentSpeech[i].draft = draft
            }
            for i in outgoing.indices where outgoing[i].attachments.contains(where: { files.contains($0.id) && !$0.base64.isEmpty }) {
                outgoing[i].releaseBytes()
            }
        }
        var changed = false
        for row in saved.outgoing {
            if !row.receipt.saved { row.receipt.saved = true }
            guard row.withdrawal != nil, let current = outgoingSend(row.id), current.receipt === row.receipt,
                  current.withdrawal != nil else { continue }
            changed = true
            if row.removingHere {
                withdrawRun(row.id)
                sendProgress[row.id] = nil
                outgoing.removeAll { $0.id == row.id }
            } else { updateOutgoing(row.id) { $0.withdrawal = nil } }
        }
        installingHeld = false
        if changed { settleOutgoing() }
    }

    func retryWithdrawal(_ id: UUID) {
        guard outgoingSend(id)?.withdrawal == .failed else { return }
        updateOutgoing(id) { $0.savingWithdrawal() }
    }

    func saveChat() async {
        guard isRestored else { return }
        do { try await checkpoint() }
        catch {
            guard !outgoing.contains(where: { $0.withdrawal == .failed }) else { return }
            errorBanner = "This \(PhoneDevice.name) couldn't save your chat: \(error.localizedDescription)"
        }
    }

    func restored() async {
        restore()
        await restorationTask?.value
    }

    func restore() {
        guard !isRestored, restorationTask == nil else { return }
        restorationTask = Task { [self] in
            do {
                adopt(try await heldFile.read())
            } catch {
                let failure = "Your saved messages could not be read: \(error.localizedDescription). They are kept on this \(PhoneDevice.name)."
                restorationFailure = failure
                errorBanner = failure
            }
            restorationTask = nil
            if sessionSwitchGeneration == 0 { isSwitchingSession = false }
            guard isRestored else { return }
            do { try await takeKeptReplies() }
            catch { errorBanner = "A reply you typed in a notification is kept, but this \(PhoneDevice.name) couldn't put it in your chat: \(error.localizedDescription)" }
            if sessionSwitchGeneration == 0, selectedSessionID == nil,
               let begun = begunHere.first(where: { begun in outgoing.contains { $0.sessionID == begun } }) {
                setSelectedSessionID(begun)
            }
            settleOutgoing()
            if sharedInboxRequested { importSharedItems() }
            scheduleQueuedSendDrain()
        }
    }

    private func adopt(_ saved: ChatHeld) {
        FirstQuestion.shared.committed(saved.drafts)
        isRestored = true
        if let restorationFailure, errorBanner == restorationFailure { errorBanner = nil }
        restorationFailure = nil
        for row in saved.outgoing { row.receipt.saved = true }
        let restored = Set(saved.outgoing.map(\.id))
        outgoing = saved.outgoing + outgoing.filter { !restored.contains($0.id) }
        releasedIDs = saved.releasedIDs
        unsentSpeech = saved.unsentSpeech.filter { !wasSubmitted($0.id) } + unsentSpeech
        importedShares = saved.importedShares
        readingMarks = saved.readingMarks ?? []
        let typed = drafts
        drafts = []
        for draft in saved.drafts + typed { bringBack(draft, ahead: false) }
        draftReloads += 1
    }

    func wasSubmitted(_ id: UUID) -> Bool {
        outgoing.contains { $0.id == id } || releasedIDs.contains(id.uuidString)
    }

    func noteReleased(_ run: String) {
        releasedIDs = Array((releasedIDs.filter { $0 != run } + [run]).suffix(64))
    }
}
