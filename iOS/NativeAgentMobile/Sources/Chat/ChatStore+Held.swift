import Foundation
import NativeAgentShared
// Blueprint: | `ChatStore+Held.swift` | Reading the saved chat, as often as it takes, and writing it: everything changed in one step goes to disk in one write |

extension ChatStore {
    private var held: ChatHeld {
        ChatHeld(outgoing: outgoing, unsentSpeech: unsentSpeech, drafts: speakingDrafts.map { $0.draft } + drafts,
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
        guard isRestored, !heldSaveScheduled else { return }
        heldSaveScheduled = true
        Task { [weak self] in
            guard let self else { return }
            heldSaveScheduled = false
            await saveChat()
        }
    }

    func checkpoint() async throws {
        guard admitChatMutation() else { throw DeviceSyncError.underlying(message: chatMutationRefusal ?? "Your saved messages are still loading.") }
        let snapshot = held
        try await heldFile.commit(snapshot)
        for row in snapshot.outgoing where !row.receipt.saved { row.receipt.saved = true }
    }

    func saveChat() async {
        guard isRestored else { return }
        do { try await checkpoint() }
        catch { errorBanner = "This iPhone couldn't save your chat: \(error.localizedDescription)" }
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
                let failure = "Your saved messages could not be read: \(error.localizedDescription). They are kept on this iPhone."
                restorationFailure = failure
                errorBanner = failure
            }
            restorationTask = nil
            if sessionSwitchGeneration == 0 { isSwitchingSession = false }
            guard isRestored else { return }
            do { try await takeKeptReplies() }
            catch { errorBanner = "A reply you typed in a notification is kept, but this iPhone couldn't put it in your chat: \(error.localizedDescription)" }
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
