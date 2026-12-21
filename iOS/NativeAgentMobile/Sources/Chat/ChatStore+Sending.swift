import Foundation
import SwiftUI
import UIKit
import NativeAgentShared
// Blueprint: | `ChatStore+Sending.swift` | Queued chat requests, send, retry, steer and Stop |

enum QueuedSendStripAction: Equatable {
    case steer(UUID)
    case send(UUID)

    static func resolve(id: UUID, isLoading: Bool) -> Self {
        isLoading ? .steer(id) : .send(id)
    }

    var primaryTitle: String {
        switch self {
        case .steer: "Steer"
        case .send: "Send"
        }
    }

    func menuTitle(position: Int, preview: String) -> String {
        switch self {
        case .steer: "Steer \(position) now: \(preview)"
        case .send: "Send \(position) now: \(preview)"
        }
    }

    func apply(onSteer: (UUID) -> Void, onSend: (UUID) -> Void) {
        switch self {
        case .steer(let id): onSteer(id)
        case .send(let id): onSend(id)
        }
    }
}

extension ChatStore {
    @discardableResult
    func enqueueSend(_ queued: QueuedChatSend) -> Bool {
        guard admitChatMutation() else { return false }
        let sessionKey = queueSessionKey(queued.sessionID)
        guard queuedSends.filter({ queueSessionKey($0.sessionID) == sessionKey
            && !inFlightSendIDs.contains($0.id.uuidString) }).count < QueuedChatSend.maxPerSession else {
            errorBanner = "Send-next queue is full (20 messages)"
            return false
        }
        queuedSends.append(queued)
        return true
    }

    @discardableResult
    func send(
        text: String,
        client: PairedMacClient,
        controls: ChatRuntimeControls = .defaults,
        appendUser: Bool = true,
        attachments: [MultimodalAttachment] = [],
        reusePlaceholderId: UUID? = nil,
        retainedUserMessageID: UUID? = nil,
        suppressRemoteUserAppend: Bool = false,
        replacementAssistantMessageID: UUID? = nil,
        onFailure: (() -> Void)? = nil,
        emitHaptic: Bool = true,
        talkOnlySpeech: Bool? = nil,
        queuedSendID requested: UUID? = nil,
        steer: Bool = false
    ) -> Bool {
        guard (!text.isEmpty || !attachments.isEmpty), !isSwitchingSession, admitChatMutation() else { return false }
        guard let pairing = AgentNameCache.fingerprint(client.pairingStore?.iCloudPairingSecret) else {
            errorBanner = "Connect this iPhone to a Mac before submitting."
            return false
        }
        if let requested,
           queuedSends.first(where: { $0.id == requested })?.pairingFingerprint != pairing {
            errorBanner = "This saved message belongs to another pairing. Submit it as a new message to send it here."
            return false
        }
        let attachments = ChatAttachmentTypeResolver.submittingSpeech(attachments, text: text)
        PhoneSenses.shared.wake()
        if isLoading, !steer {
            guard appendUser else { return false }
            return enqueueBusySend(text: text, controls: controls, attachments: attachments, pairing: pairing,
                                   emitHaptic: emitHaptic, talkOnlySpeech: talkOnlySpeech)
        }
        if selectedSessionID == nil,
           !queuedSends.contains(where: { $0.id == requested && $0.preparedMessage != nil }) {
            let session = defaultPhoneConversationID()
            migrateQueuedSends(from: nil, to: session, unsignedOnly: true)
            setSelectedSessionID(session)
        }
        let queuedSendID: UUID
        if let requested {
            queuedSendID = requested
        } else {
            guard let retained = retainSend(text: text, controls: controls, attachments: attachments, pairing: pairing,
                suppressRemoteUserAppend: suppressRemoteUserAppend, replacementAssistantMessageID: replacementAssistantMessageID,
                talkOnlySpeech: talkOnlySpeech) else { return false }
            queuedSendID = retained
        }
        let transcript = prepareSendTranscript(queuedSendID: queuedSendID, text: text, attachments: attachments,
            appendUser: appendUser, emitHaptic: emitHaptic, retainedUserMessageID: retainedUserMessageID,
            reusePlaceholderId: reusePlaceholderId, steer: steer)
        startSendTransport(transcript, queuedSendID: queuedSendID, text: text, client: client, controls: controls,
            attachments: attachments, pairing: pairing, suppressRemoteUserAppend: suppressRemoteUserAppend,
            replacementAssistantMessageID: replacementAssistantMessageID, onFailure: onFailure, steer: steer)
        return true
    }

    var existingDefaultPhoneConversationID: String? {
        locallyCreatedSessionID ?? iCloudSyncEngine.shared.availableChatAnchorID
    }

    func defaultPhoneConversationID() -> String {
        if let existingDefaultPhoneConversationID { return existingDefaultPhoneConversationID }
        let session = UUID().uuidString
        markLocallyCreatedSession(session)
        return session
    }

    private func enqueueBusySend(
        text: String, controls: ChatRuntimeControls, attachments: [MultimodalAttachment], pairing: String,
        emitHaptic: Bool, talkOnlySpeech: Bool?
    ) -> Bool {
        let queued = QueuedChatSend(
            id: UUID(),
            sessionID: selectedSessionID,
            text: text,
            controls: controls,
            attachments: attachments,
            createdAt: Date(), pairingFingerprint: pairing, talkOnlySpeech: talkOnlySpeech
        )
        guard enqueueSend(queued) else { return false }
        if emitHaptic { Haptics.send() }
        return true
    }

    private func retainSend(
        text: String, controls: ChatRuntimeControls, attachments: [MultimodalAttachment], pairing: String,
        suppressRemoteUserAppend: Bool, replacementAssistantMessageID: UUID?, talkOnlySpeech: Bool?
    ) -> UUID? {
        let retained = QueuedChatSend(
            id: UUID(), sessionID: selectedSessionID, text: text,
            controls: controls, attachments: attachments, createdAt: Date(), pairingFingerprint: pairing,
            suppressRemoteUserAppend: suppressRemoteUserAppend,
            replacementAssistantMessageID: replacementAssistantMessageID,
            talkOnlySpeech: talkOnlySpeech
        )
        guard enqueueSend(retained) else { return nil }
        return retained.id
    }

    private typealias SendTranscript = (
        appendedUserId: UUID?, placeholderId: UUID, targetSessionID: String?, correlationID: String, preparedMessage: BridgeMessage?
    )

    private func prepareSendTranscript(
        queuedSendID: UUID, text: String, attachments: [MultimodalAttachment], appendUser: Bool, emitHaptic: Bool,
        retainedUserMessageID: UUID?, reusePlaceholderId: UUID?, steer: Bool
    ) -> SendTranscript {
        if appendUser && emitHaptic {
            Haptics.send()
        }
        var appendedUserId = retainedUserMessageID
        if appendUser {
            let summaries = attachments.map {
                ChatAttachmentSummary($0, fallbackName: $0.type == "image" ? "Photo" : "Attachment")
            }
            let userMsg = ChatMessage(
                id: queuedSendID, role: .user, text: text, attachments: summaries)
            withAnimation(AppMotion.entranceSystem) {
                if !messages.contains(where: { $0.id == userMsg.id }) {
                    messages.append(userMsg)
                }
            }
            appendedUserId = userMsg.id
        }
        let placeholderId: UUID
        if let reuse = reusePlaceholderId,
           let idx = messages.firstIndex(where: { $0.id == reuse }) {
            var reused = messages[idx]
            reused.text = ""
            reused.isStreaming = true
            reused.completionState = nil
            reused.failureDetail = nil
            reused.toolEvents = []
            messages[idx] = reused
            placeholderId = reuse
        } else {
            let placeholder = ChatMessage(role: .assistant, text: "", isStreaming: true)
            withAnimation(AppMotion.entranceSystem) {
                messages.append(placeholder)
            }
            placeholderId = placeholder.id
        }
        if !steer {
            loadingPlaceholderID = placeholderId
            isLoading = true
        }
        streamingHintsByMessageId[placeholderId] = ChatWaitStatusPresentation.unacknowledged
        if let index = queuedSends.firstIndex(where: { $0.id == queuedSendID }) {
            queuedSends[index].placeholderID = placeholderId
        }
        let targetSessionID = selectedSessionID
        let correlationID = queuedSendID.uuidString
        for index in messages.indices where messages[index].id == appendedUserId || messages[index].id == placeholderId {
            messages[index].runId = correlationID
            messages[index].awaitingMacTranscript = true
        }
        let preparedMessage = queuedSends.first { $0.id == queuedSendID }?.preparedMessage
        return (appendedUserId, placeholderId, targetSessionID, correlationID, preparedMessage)
    }

    private func startSendTransport(
        _ transcript: SendTranscript, queuedSendID: UUID, text: String, client: PairedMacClient, controls: ChatRuntimeControls,
        attachments: [MultimodalAttachment], pairing: String, suppressRemoteUserAppend: Bool, replacementAssistantMessageID: UUID?,
        onFailure: (() -> Void)?, steer: Bool
    ) {
        let (appendedUserId, placeholderId, targetSessionID, correlationID, preparedMessage) = transcript
        if !steer { sendTask?.cancel() }
        inFlightSendIDs.insert(correlationID)
        let pendingArgs = ChatPendingExchange.RetainedRequest(
            text: text,
            controls: controls,
            attachments: attachments,
            appendedUserId: appendedUserId,
            suppressRemoteUserAppend: suppressRemoteUserAppend ? true : nil,
            replacementAssistantMessageID: replacementAssistantMessageID,
            talkOnlySpeech: queuedSends.first { $0.id == queuedSendID }?.talkOnlySpeech
        )
        pendingICloudPlaceholders[correlationID] = placeholderId
        openPendingExchange(
            correlationID: correlationID,
            sessionID: targetSessionID,
            placeholderID: placeholderId,
            args: pendingArgs
        )
        retiredPendingPlaceholders.removeValue(forKey: correlationID)
        let transport = Task {
            defer {
                inFlightSendIDs.remove(correlationID)
            }
            do {
                let messageId = try await client.sendMessage(
                    text,
                    sessionID: targetSessionID,
                    controls: controls,
                    attachments: attachments,
                    suppressRemoteUserAppend: suppressRemoteUserAppend,
                    replacementAssistantMessageID: replacementAssistantMessageID,
                    messageID: correlationID,
                    preparedMessage: preparedMessage,
                    expectedPairing: pairing,
                    onPrepared: { [self] message in
                        try await storage.flush()
                        guard let index = queuedSends.firstIndex(where: { $0.id == queuedSendID }) else {
                            throw CancellationError()
                        }
                        queuedSends[index].preparedMessage = message
                        queuedSends[index].placeholderID = placeholderId
                        try await checkpointQueuedSend(queuedSendID)
                    }
                )
                noteDeliveryAccepted(correlationID)
                guard !Task.isCancelled else { return }
                guard sendCompletionOwnsReply(correlationID, placeholderId: placeholderId) else { return }
                guard pendingICloudPlaceholders[correlationID] != nil,
                      !resolvedICloudReplyIds.contains(messageId) else { return }
                if messageId != correlationID {
                    pendingICloudPlaceholders.removeValue(forKey: correlationID)
                    for index in messages.indices where messages[index].runId == correlationID {
                        messages[index].runId = messageId
                    }
                }
                pendingICloudPlaceholders[messageId] = placeholderId
                renamePendingExchange(from: correlationID, to: messageId)
                if messageId != correlationID { onTalkRunRenamed?(correlationID, messageId) }
                showWaitStatus(correlationID: messageId)
                retiredPendingPlaceholders.removeValue(forKey: messageId)
                armReplyStatus()
            } catch {
                guard !Task.isCancelled else { return }
                guard sendCompletionOwnsReply(correlationID, placeholderId: placeholderId) else { return }
                if pendingExchanges[correlationID]?.acknowledged == true { return }
                if error is DeviceSyncSendOutcomeUnknown {
                    markDeliveryUnconfirmed(correlationID)
                    armReplyStatus()
                    return
                }
                pendingICloudPlaceholders.removeValue(forKey: correlationID)
                closePendingExchange(correlationID)
                guard !Task.isCancelled else { return }
                if messages.contains(where: { $0.id == placeholderId }) {
                    transportPausedQueueSessionKeys.insert(queueSessionKey(targetSessionID))
                    failPlaceholder(id: placeholderId, text: "Send failed — retry when ready.")
                    errorBanner = "Send failed: \(error.localizedDescription)"
                    onFailure?()
                }
                releaseLoading(for: placeholderId)
                onTalkReply?(correlationID, "", true, "Send failed: \(error.localizedDescription). The message remains in Chat for review.")
            }
        }
        if !steer { sendTask = transport }
    }

    func sendCompletionOwnsReply(_ correlationID: String, placeholderId: UUID) -> Bool {
        if resolvedICloudReplyIds.contains(correlationID) {
            return false
        }
        return pendingExchanges[correlationID] != nil
            && (pendingICloudPlaceholders[correlationID] == placeholderId
                || retiredPendingPlaceholders[correlationID] == placeholderId)
    }

    func stoppableRunIDs(client: PairedMacClient) -> Set<String> {
        let pairing = AgentNameCache.fingerprint(client.pairingStore?.iCloudPairingSecret)
        let steers = queuedSends.filter {
            $0.awaitingSteerOutcome == true && $0.sessionID == selectedSessionID && $0.pairingFingerprint == pairing
        }
        return activeTurnRunIDs.union(steers.map { $0.id.uuidString })
    }

    func stop(client: PairedMacClient) {
        if !queuedSendsForSelectedSession.isEmpty {
            pausedQueueSessionKeys.insert(queueSessionKey(selectedSessionID))
        }
        let stoppedSessionID = selectedSessionID
        let stoppedRunIDs = stoppableRunIDs(client: client).sorted()
        guard !stoppedRunIDs.isEmpty else { return }
        pausedQueueSessionKeys.insert(queueSessionKey(stoppedSessionID))
        for run in stoppedRunIDs {
            if let placeholder = pendingICloudPlaceholders[run] ?? pendingExchanges[run]?.placeholderID {
                releaseLoading(for: placeholder)
            }
        }
        errorBanner = "Stop requested. Waiting for your Mac to confirm."
        Task {
            do {
                try await client.cancelChat(sessionID: stoppedSessionID, runIDs: stoppedRunIDs)
            } catch {
                guard stoppedRunIDs.contains(where: { run in
                    (pendingExchanges[run].map { !$0.isExpired } ?? false) || liveTurnBubbles[run] != nil
                        || queuedSends.contains { $0.id.uuidString == run && $0.awaitingSteerOutcome == true }
                }) else { return }
                errorBanner = "Not sure Stop worked: \(error.localizedDescription). Still watching the original request."
            }
        }
    }

    func canRemoveQueuedSend(_ queued: QueuedChatSend) -> Bool {
        queued.awaitingSteerOutcome != true
            || (pendingRetryClient?.pairingStore?.iCloudPairingSecret != nil && !canDeliverQueuedSend(queued))
    }

    func removeQueuedSend(_ id: UUID) {
        guard let queued = queuedSends.first(where: { $0.id == id }), canRemoveQueuedSend(queued) else { return }
        queuedSends.removeAll { $0.id == id }
        let key = queueSessionKey(selectedSessionID)
        if queuedSendsForSelectedSession.isEmpty {
            pausedQueueSessionKeys.remove(key)
            transportPausedQueueSessionKeys.remove(key)
        }
    }

    func sendQueuedNow(_ id: UUID, client: PairedMacClient) {
        guard let queued = queuedSends.first(where: { $0.id == id }), canDeliverQueuedSend(queued),
              queued.awaitingSteerOutcome != true else { return }
        if pendingExchanges[id.uuidString]?.deliveryUnconfirmed == true {
            sendAsOwnMessage(id, client: client)
            return
        }
        guard promoteQueuedSend(id) else { return }
        let key = queueSessionKey(selectedSessionID)
        pausedQueueSessionKeys.remove(key)
        transportPausedQueueSessionKeys.remove(key)
        guard isLoading, let session = Self.cleanSessionID(selectedSessionID),
              let index = queuedSends.firstIndex(where: { $0.id == id && $0.sessionID == session }) else {
            scheduleQueuedSendDrain()
            return
        }
        guard queued.attachments.isEmpty else {
            sendAsOwnMessage(id, client: client)
            return
        }
        queuedSends[index].awaitingSteerOutcome = true
        Task { @MainActor in
            do {
                try await checkpointQueuedSend(id)
            } catch {
                clearPendingSteer(id)
                errorBanner = "Steer could not be saved: \(error.localizedDescription)"
                return
            }
            do {
                if try await client.steerChat(sessionID: session, runID: id.uuidString, text: queued.text) { return }
                if clearPendingSteer(id), !pausedQueueSessionKeys.contains(key) { sendAsOwnMessage(id, client: client) }
            } catch {
                guard queuedSends.contains(where: { $0.id == id && $0.awaitingSteerOutcome == true }) else { return }
                switch error as? SyncError {
                case .macRejected, .notSigned, .notSetup, .sendFailed, .busy:
                    clearPendingSteer(id)
                    errorBanner = error.localizedDescription
                default:
                    errorBanner = "The Mac hasn't confirmed Steer: \(error.localizedDescription)"
                }
            }
        }
    }

    @discardableResult
    func clearPendingSteer(_ id: UUID) -> Bool {
        guard let index = queuedSends.firstIndex(where: { $0.id == id && $0.awaitingSteerOutcome == true }) else { return false }
        queuedSends[index].awaitingSteerOutcome = nil
        return true
    }

    func sendAsOwnMessage(_ id: UUID, client: PairedMacClient) {
        guard let next = queuedSends.first(where: { $0.id == id }),
              queueSessionKey(next.sessionID) == queueSessionKey(selectedSessionID),
              next.awaitingSteerOutcome != true else { return }
        _ = send(text: next.text, client: client, controls: next.controls,
                 appendUser: next.userMessageID == nil && !next.suppressRemoteUserAppend,
                 attachments: next.attachments, reusePlaceholderId: next.placeholderID,
                 retainedUserMessageID: next.userMessageID,
                 suppressRemoteUserAppend: next.suppressRemoteUserAppend,
                 replacementAssistantMessageID: next.replacementAssistantMessageID,
                 emitHaptic: false, queuedSendID: next.id, steer: true)
    }

    func resumeQueuedSends(startingWith id: UUID? = nil) {
        if let id, pendingExchanges[id.uuidString]?.deliveryUnconfirmed == true {
            if let client = pendingRetryClient { sendQueuedNow(id, client: client) }
            return
        }
        if let id { _ = promoteQueuedSend(id) }
        pausedQueueSessionKeys.remove(queueSessionKey(selectedSessionID))
        transportPausedQueueSessionKeys.remove(queueSessionKey(selectedSessionID))
        scheduleQueuedSendDrain()
    }

    func submitSavedSendToCurrentPairing(_ id: UUID, client: PairedMacClient) {
        guard let saved = queuedSends.first(where: { $0.id == id }), !canDeliverQueuedSend(saved) else { return }
        if send(text: saved.text, client: client, controls: saved.controls, attachments: saved.attachments,
                talkOnlySpeech: saved.talkOnlySpeech) {
            removeQueuedSend(id)
        }
    }

    func recoverQueuedSendTransport() {
        guard !transportPausedQueueSessionKeys.isEmpty else { return }
        transportPausedQueueSessionKeys.removeAll()
        scheduleQueuedSendDrain()
    }

    @discardableResult
    func promoteQueuedSend(_ id: UUID) -> Bool {
        guard let index = queuedSends.firstIndex(where: { $0.id == id }) else { return false }
        let selected = queuedSends.remove(at: index)
        let key = queueSessionKey(selected.sessionID)
        let insertion = queuedSends.firstIndex { queueSessionKey($0.sessionID) == key } ?? queuedSends.endIndex
        queuedSends.insert(selected, at: insertion)
        return true
    }

    func migrateQueuedSends(from oldSessionID: String?, to newSessionID: String, unsignedOnly: Bool = false) {
        let oldKey = queueSessionKey(oldSessionID)
        let newKey = queueSessionKey(newSessionID)
        guard oldKey != newKey else { return }
        for index in queuedSends.indices where queueSessionKey(queuedSends[index].sessionID) == oldKey
            && (!unsignedOnly || queuedSends[index].preparedMessage == nil) {
            queuedSends[index].sessionID = newSessionID
        }
        if pausedQueueSessionKeys.remove(oldKey) != nil {
            pausedQueueSessionKeys.insert(newKey)
        }
        if transportPausedQueueSessionKeys.remove(oldKey) != nil {
            transportPausedQueueSessionKeys.insert(newKey)
        }
    }

    func scheduleQueuedSendDrain() {
        guard !isLoading, !isSwitchingSession, !isSelectedQueuePaused,
              !queuedSendsForSelectedSession.isEmpty,
              pendingRetryClient != nil
        else { return }
        Task { @MainActor [weak self] in
            await Task.yield()
            self?.drainNextQueuedSendIfPossible()
        }
    }

    private func drainNextQueuedSendIfPossible() {
        guard !isLoading, !isSwitchingSession, !isSelectedQueuePaused,
              let client = pendingRetryClient,
              let next = queuedSendsForSelectedSession.first(where: {
                  canDeliverQueuedSend($0) && $0.awaitingSteerOutcome != true
                      && pendingExchanges[$0.id.uuidString]?.deliveryUnconfirmed != true
              })
        else { return }
        let accepted = send(
            text: next.text,
            client: client,
            controls: next.controls,
            appendUser: next.userMessageID == nil && !next.suppressRemoteUserAppend,
            attachments: next.attachments,
            reusePlaceholderId: next.placeholderID,
            retainedUserMessageID: next.userMessageID,
            suppressRemoteUserAppend: next.suppressRemoteUserAppend,
            replacementAssistantMessageID: next.replacementAssistantMessageID,
            onFailure: { [weak self] in
                guard let self else { return }
                self.transportPausedQueueSessionKeys.insert(self.queueSessionKey(next.sessionID))
            },
            emitHaptic: false,
            queuedSendID: next.id
        )
        if !accepted {
            pausedQueueSessionKeys.insert(queueSessionKey(next.sessionID))
        }
    }

    var regenerationTarget: (id: UUID, sessionID: String, prompt: String)? {
        let messages = self.messages
        guard !isLoading, !isSwitchingSession, let sessionID = selectedSessionID,
              let assistantIndex = messages.lastIndex(where: { $0.role == .assistant }),
              let user = messages[..<assistantIndex].last(where: { $0.role == .user }) else { return nil }
        let id = messages[assistantIndex].id
        let prompt = user.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, macPublishedMessageIDs.contains(id) else { return nil }
        return (id, sessionID, prompt)
    }

    func regenerate(_ id: UUID, in sessionID: String, client: PairedMacClient, controls: ChatRuntimeControls = .defaults) {
        guard let target = regenerationTarget, target.id == id, target.sessionID == sessionID else { return }
        send(
            text: target.prompt,
            client: client,
            controls: controls,
            appendUser: false,
            suppressRemoteUserAppend: true,
            replacementAssistantMessageID: id
        )
    }

    func sendNow(messageId placeholderId: UUID, client: PairedMacClient) {
        guard !isLoading, !isSwitchingSession,
              let record = expiredExchange(for: placeholderId),
              let pairing = AgentNameCache.fingerprint(client.pairingStore?.iCloudPairingSecret)
        else { return }
        let args = record.request
        let pendingId = record.correlationID
        let retained = QueuedChatSend(
            id: UUID(),
            sessionID: selectedSessionID,
            text: args.text,
            controls: args.controls,
            attachments: args.attachments,
            createdAt: Date(),
            placeholderID: placeholderId,
            userMessageID: args.appendedUserId,
            pairingFingerprint: pairing,
            suppressRemoteUserAppend: args.suppressRemoteUserAppend == true,
            replacementAssistantMessageID: args.replacementAssistantMessageID,
            talkOnlySpeech: args.talkOnlySpeech
        )
        guard enqueueSend(retained) else { return }
        let retainedID = retained.id
        retiredPendingPlaceholders.removeValue(forKey: pendingId)
        closePendingExchange(pendingId)
        errorBanner = nil
        send(
            text: args.text,
            client: client,
            controls: args.controls,
            appendUser: false,
            attachments: args.attachments,
            reusePlaceholderId: placeholderId,
            retainedUserMessageID: args.appendedUserId,
            suppressRemoteUserAppend: args.suppressRemoteUserAppend == true,
            replacementAssistantMessageID: args.replacementAssistantMessageID,
            queuedSendID: retainedID
        )
    }

}
