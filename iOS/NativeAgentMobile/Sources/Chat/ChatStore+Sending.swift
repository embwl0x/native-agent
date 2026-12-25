import Foundation
import NativeAgentShared
// Blueprint: | `ChatStore+Sending.swift` | Sending: kept here first, then on its way in the order it was said, with where a spoken answer was cut short before it; Send now, Answer again and Stop |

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

    func submit(_ draft: ChatDraft, client: PairedMacClient, speech: UnsentSpeech? = nil) -> ChatSubmission {
        let id = speech?.id ?? UUID(), speaking = speech?.isOnItsWay == true
        var draft = draft
        if let speech {
            let typed = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
            draft.text = typed.isEmpty ? speech.text : typed + "\n" + speech.text
            draft.controls.unsureWords = speech.unsure
        }
        let outcome = send(text: ChatDraft.words(draft.text, attachments: draft.attachments), inHand: draft.inHand,
                           client: client, controls: draft.controls, attachments: draft.attachments, speaking: speaking, retainedAs: id)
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
        retainedAs submissionID: UUID? = nil
    ) -> ChatSubmission {
        if let submissionID, wasSubmitted(submissionID) { return .accepted(submissionID) }
        guard !text.isEmpty || handed != nil || !attachments.isEmpty else { return .refused("There is nothing to send.") }
        guard !isSwitchingSession else { return .refused("The conversation is still opening.") }
        guard admitChatMutation() else { return .refused(chatMutationRefusal ?? "Saved messages could not be read.") }
        guard let pairing = AgentNameCache.fingerprint(client.pairingStore?.iCloudPairingSecret) else {
            return refuseSend("Connect this iPhone to a Mac before sending.")
        }
        PhoneSenses.shared.wake()
        bindConversation()
        let place = queueSessionKey(selectedSessionID)
        var controls = controls
        let here = ReadingPlace(pairing: pairing, session: place)
        let mark = replacedID == nil ? readingMarks.firstIndex { $0.place == here && $0.pending } : nil
        controls.heardTo = mark.map { readingMarks[$0].cut }
        let during: ZoneMessage.During = speaking ? (attachments.isEmpty && inHand == nil ? .joins : .beside) : .waits
        let row = OutgoingSend(
            id: submissionID ?? UUID(), sessionID: selectedSessionID, text: text, handed: handed, inHand: inHand, controls: controls, attachments: attachments,
            createdAt: Date(), pairingFingerprint: pairing, suppressRemoteUserAppend: replacedID != nil,
            replacementAssistantMessageID: replacedID, duringReply: during, isBehind: during == .waits && isLoading)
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
            guard let row = outgoingSend(id), row.reached == .waiting else { return }
            var draft = draft
            draft.session = queueSessionKey(row.sessionID)
            draft.pairing = row.pairingFingerprint
            removeQueuedSend(id)
            bringBack(draft, ahead: true)
            errorBanner = "This iPhone couldn't save your message, so it's back in the box below. \(OutgoingStop(cause: .phoneStorage).line)"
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
            && canDeliverQueuedSend(send) && !isOnlyKept(send.id) {
            let key = queueSessionKey(send.sessionID)
            guard !seen.contains(key) else { continue }
            if let stopped = send.stopped {
                if stopped.holdsThoseBehind { seen.insert(key) }
                continue
            }
            seen.insert(key)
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

    func stop(client: PairedMacClient) {
        let session = selectedSessionID
        let runs = openRuns.union(takenHere).sorted()
        voiceLine?.stopAnswer()
        setDownWaiting(in: session)
        guard !runs.isEmpty else { return }
        errorBanner = Self.stopping
        Task {
            do { try await client.cancelChat(sessionID: session, runIDs: runs) }
            catch {
                guard !openRuns.union(takenHere).isDisjoint(with: runs) else { return }
                errorBanner = "Not sure Stop worked: \(error.localizedDescription). Still watching the original request."
            }
        }
    }

    func sendQueuedNow(_ id: UUID) {
        bindConversation()
        guard let queued = outgoingSend(id), canDeliverQueuedSend(queued), queued.reached != .taken, queued.pull != .away else { return }
        let during: ZoneMessage.During = queued.attachments.isEmpty && queued.inHand == nil ? .joins : .beside
        ownRuns[id.uuidString] = ownRuns[id.uuidString] ?? false
        var row = queued
        row.awaitingContact = false
        row.stopped = nil
        if row.pull == .aside { row.pull = .again }
        row.duringReply = during
        row.isBehind = false
        let key = queueSessionKey(row.sessionID)
        var rows = outgoing.filter { $0.id != id }
        rows.insert(row, at: rows.firstIndex { queueSessionKey($0.sessionID) == key } ?? rows.endIndex)
        outgoing = rows
        settleOutgoing()
        advance()
    }

    func submitSavedSendToCurrentPairing(_ id: UUID, from box: ChatBox, client: PairedMacClient) {
        guard let target = box.destination() else { return }
        guard let saved = outgoingSend(id), !canDeliverQueuedSend(saved) else { return }
        Task {
            do { try await readBytes(id) }
            catch {
                errorBanner = OutgoingStop(error).line
                return
            }
            guard box.stillShowing(target) else {
                errorBanner = "I kept your message unsent because the conversation changed."
                return
            }
            guard let saved = outgoingSend(id), !canDeliverQueuedSend(saved) else { return }
            var subject = saved.inHand
            if let held = subject, var mark = held.spot {
                mark.rendition = .unknown
                subject = InHand(held.kind, line: held.line, message: "")
                subject?.spot = mark
            }
            guard case .accepted = send(text: saved.text, handed: saved.handed, inHand: subject, client: client,
                                        controls: saved.controls, attachments: saved.attachments) else { return }
            removeOutgoing(id)
        }
    }

    func scheduleQueuedSendDrain() {
        guard !drainScheduled, isRestored else { return }
        drainScheduled = true
        Task { [weak self] in
            guard let self else { return }
            drainScheduled = false
            do { try await takeKeptReplies() }
            catch { errorBanner = "A reply you typed in a notification is kept, but this iPhone couldn't save it in your chat: \(error.localizedDescription)" }
            advance()
        }
    }

    func regenerate(_ id: UUID, in sessionID: String, client: PairedMacClient, controls: ChatRuntimeControls) {
        guard let target = regenerationTarget, target.id == id, target.sessionID == sessionID else { return }
        send(text: target.prompt, client: client, controls: controls, replacing: id)
    }
}
