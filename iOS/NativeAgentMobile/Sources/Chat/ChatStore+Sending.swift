import Foundation
import NativeAgentShared
// Blueprint: | `ChatStore+Sending.swift` | Sending: kept here first, then on its way in the order it was said, one at a time in the conversation and the rest above the box until their turn, with where a spoken answer was cut short before it; Send now, Answer again and Stop |

enum ChatSubmission: Equatable, Sendable {
    case accepted(UUID)
    case refused(String)
}

extension ChatStore {
    @discardableResult
    func enqueueSend(_ queued: OutgoingSend) -> Bool {
        guard admitChatMutation() else { return false }
        outgoing.append(queued)
        return true
    }

    func submit(_ draft: ChatDraft, client: PairedMacClient, speech: UnsentSpeech? = nil, viewpoint: MessageViewpoint?) -> ChatSubmission {
        let id = speech?.id ?? UUID(), speaking = speech?.isOnItsWay == true
        var draft = draft
        if let speech {
            let typed = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
            draft.text = typed.isEmpty ? speech.text : typed + "\n" + speech.text
            draft.controls.unsureWords = speech.unsure
        }
        let outcome = send(text: ChatDraft.words(draft.text, attachments: draft.attachments), inHand: draft.inHand,
                           client: client, controls: draft.controls, attachments: draft.attachments, speaking: speaking, retainedAs: id, viewpoint: viewpoint)
        if case .accepted = outcome {
            if speech != nil { discardUnsentSpeech(id) }
            else { Task { [draft] in await holdSubmission(id, else: draft) } }
        }
        return outcome
    }

    @discardableResult
    func send(
        text: String,
        handed: String? = nil,
        inHand: InHand? = nil,
        client: PairedMacClient,
        controls: ChatRuntimeControls,
        attachments: [MultimodalAttachment] = [],
        replacing replacedID: UUID? = nil,
        speaking: Bool = false,
        retainedAs submissionID: UUID? = nil,
        viewpoint: MessageViewpoint? = nil
    ) -> ChatSubmission {
        if let submissionID, wasSubmitted(submissionID) { return .accepted(submissionID) }
        guard !text.isEmpty || handed != nil || !attachments.isEmpty else { return .refused("There is nothing to send.") }
        guard !isSwitchingSession else { return .refused("The conversation is still opening.") }
        guard admitChatMutation() else { return .refused(chatMutationRefusal ?? "Saved messages could not be read.") }
        guard client.pairingStore?.repairPaused != true else { return refuseSend("I’m still reconnecting. Your draft stays here.") }
        guard let pairing = AgentNameCache.fingerprint(client.pairingStore?.iCloudPairingSecret) else {
            return refuseSend("Connect this \(PhoneDevice.name) to a Mac before sending.")
        }
        PhoneSenses.shared.wake()
        bindConversation()
        let place = queueSessionKey(selectedSessionID)
        var controls = controls
        let here = ReadingPlace(pairing: pairing, session: place)
        let mark = replacedID == nil ? readingMarks.firstIndex { $0.place == here && $0.pending } : nil
        let interruption = controls.heardTo
        controls.heardTo = mark.map {
            let saved = readingMarks[$0]
            let cut = saved.cut.at(saved.position)
            if speaking, controls.answerHeard == true, let interruption, let submissionID,
               interruption.question == submissionID.uuidString, cut.asking(submissionID.uuidString) == interruption {
                return interruption
            }
            return cut
        }
        let during: ZoneMessage.During = speaking ? (attachments.isEmpty && inHand == nil ? .joins : .beside) : .waits
        let row = OutgoingSend(
            id: submissionID ?? UUID(), sessionID: selectedSessionID, text: text, handed: handed, inHand: inHand,
            viewpoint: viewpoint?.checked(in: shownConversation ?? ""), controls: controls, attachments: attachments,
            createdAt: Date(), pairingFingerprint: pairing, suppressRemoteUserAppend: replacedID != nil,
            replacementAssistantMessageID: replacedID, duringReply: during, isBehind: during == .waits && canStop)
        guard enqueueSend(row) else { return .refused(errorBanner ?? "Saved messages could not be read.") }
        if let mark { readingMarks[mark].pending = false }
        ownRuns[row.id.uuidString] = speaking
        if !speaking { Haptics.send() }
        advance()
        return .accepted(row.id)
    }

    private func holdSubmission(_ id: UUID, else draft: ChatDraft) async {
        guard outgoingSend(id) != nil else { return }
        do { try await checkpoint() }
        catch {
            guard let row = outgoingSend(id), row.reached == .waiting, !row.receipt.saved, row.withdrawal == nil, row.stopped == nil else { return }
            var draft = draft
            draft.session = queueSessionKey(row.sessionID)
            draft.pairing = row.pairingFingerprint
            removeOutgoing(id)
            bringBack(draft, ahead: true)
            errorBanner = "This \(PhoneDevice.name) couldn't save your message, so it's back in the box below. \(OutgoingStop(cause: .phoneStorage).line)"
        }
    }

    private func refuseSend(_ reason: String) -> ChatSubmission {
        errorBanner = reason
        return .refused(reason)
    }

    func advance() {
        guard isRestored else { return }
        if !isSwitchingSession, outgoing.contains(where: { $0.sessionID == nil && $0.stopped == nil && canDeliverQueuedSend($0) }) {
            bindConversation()
        }
        var seen: Set<String> = []
        for send in outgoing where (send.reached == .waiting || send.reached == .leaving) && send.pull == nil && send.sessionID != nil
            && send.withdrawal == nil && canDeliverQueuedSend(send) && !isOnlyKept(send.id) {
            let key = queueSessionKey(send.sessionID)
            guard !seen.contains(key) else { continue }
            if let stopped = send.stopped {
                if stopped.holdsThoseBehind { seen.insert(key) }
                continue
            }
            seen.insert(key)
            if !send.receipt.saved && importedShares.contains(send.id.uuidString) { continue }
            begin(send.id)
        }
    }

    var canStop: Bool {
        isLoading || outgoing.contains {
            isInSelectedConversation($0) && canDeliverQueuedSend($0) && $0.stopped.map(needsUser) != true && !$0.isHeldBack
        }
    }

    var takenHere: Set<String> {
        Set(outgoing.filter { isInSelectedConversation($0) && canDeliverQueuedSend($0) && $0.reached == .taken }.map(\.id.uuidString))
    }

    func stop() {
        let session = selectedSessionID
        voiceLine?.stopAnswer()
        let runs = openRuns.union(takenHere).union(setDownWaiting(in: session)).sorted()
        guard !runs.isEmpty, let pairing = currentPairing, let session else { return }
        requestStop(in: session, runs: runs, pairing: pairing)
    }

    func requestStop(in session: String, runs: [String], pairing: String) {
        let targets = runs.filter { !requestingStop.contains($0) }
        guard !targets.isEmpty else { return }
        guard iCloudSyncEngine.shared.pairingStore?.repairPaused != true else {
            errorBanner = "I can’t reach your Mac during repair. I’ll check your saved messages when I reconnect."
            return
        }
        requestingStop.formUnion(targets)
        if selectedSessionID == session { errorBanner = Self.stopping }
        Task {
            defer { requestingStop.subtract(targets) }
            let sync = iCloudSyncEngine.shared
            guard currentPairing == pairing, sync.pairingFingerprint == pairing else { return }
            do {
                try await sync.cancelChat(sessionId: session, runIDs: targets)
                if selectedSessionID == session, errorBanner == Self.stopping, !isLoading, takenHere.isEmpty,
                   !targets.contains(where: { outgoingSend($0)?.pull == .aside }) { errorBanner = nil }
            } catch {
                guard currentPairing == pairing else { return }
                for run in targets {
                    if let row = outgoingSend(run), !row.stopFiled, row.pull == .aside {
                        updateOutgoing(row.id) { $0.awaitingContact = true }
                    }
                }
                errorBanner = "I couldn’t confirm Stop. \(error.localizedDescription)"
            }
        }
    }

    func filedStop(_ action: InboxAction, pairing: String?) {
        guard let pairing, let session = action.payload["sessionId"], let names = action.payload["runId"] else { return }
        for run in names.split(separator: ",") {
            guard let row = outgoingSend(String(run)), row.pairingFingerprint == pairing, row.sessionID == session,
                  row.pull == .aside, !row.stopFiled else { continue }
            updateOutgoing(row.id) { $0.stopFiled = true }
        }
    }

    func sendQueuedNow(_ id: UUID) -> Bool {
        bindConversation()
        guard let queued = outgoingSend(id), canDeliverQueuedSend(queued), isInSelectedConversation(queued),
              queued.withdrawal == nil, !queued.isHeldBack, queued.reached != .taken else { return false }
        let during: ZoneMessage.During = queued.attachments.isEmpty && queued.inHand == nil ? .joins : .beside
        var row = queued.withdrawn ? queued.anew() : queued
        if queued.withdrawn { noteReleased(id.uuidString) }
        ownRuns[row.id.uuidString] = ownRuns[row.id.uuidString] ?? false
        row.awaitingContact = false
        row.stopped = nil
        row.duringReply = during
        row.isBehind = false
        let key = queueSessionKey(row.sessionID)
        var rows = outgoing.filter { $0.id != id }
        rows.insert(row, at: rows.firstIndex { queueSessionKey($0.sessionID) == key } ?? rows.endIndex)
        outgoing = rows
        settleOutgoing()
        advance()
        return true
    }

    func submitSavedSendToCurrentPairing(_ id: UUID, from box: ChatBox, client: PairedMacClient, accepted: @escaping @MainActor () -> Void) {
        guard box.isForShown, let saved = outgoingSend(id), belongsElsewhere(saved), saved.withdrawal == nil else { return }
        var subject = saved.inHand
        if let held = subject, var mark = held.spot {
            mark.rendition = .unknown
            subject = InHand(held.kind, line: held.line, message: "")
            subject?.spot = mark
        }
        guard case .accepted = send(text: saved.text, handed: saved.handed, inHand: subject, client: client,
                                    controls: saved.controls, attachments: saved.attachments) else { return }
        removeOutgoing(id)
        accepted()
    }

    func scheduleQueuedSendDrain() {
        guard !drainScheduled, isRestored else { return }
        drainScheduled = true
        Task { [weak self] in
            guard let self else { return }
            drainScheduled = false
            do { try await takeKeptReplies() }
            catch { errorBanner = "A reply you typed in a notification is kept, but this \(PhoneDevice.name) couldn't save it in your chat: \(error.localizedDescription)" }
            advance()
        }
    }

    func regenerate(_ id: UUID, in sessionID: String, client: PairedMacClient, controls: ChatRuntimeControls,
                    accepted: @escaping @MainActor () -> Void) {
        guard let target = regenerationTarget, target.id == id, target.sessionID == sessionID else { return }
        var controls = controls
        controls.retryQuestion = target.question
        if case .accepted = send(text: "Answer again", client: client, controls: controls, replacing: id) { accepted() }
    }
}
