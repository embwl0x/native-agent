import Foundation
import NativeAgentShared
// Blueprint: | `ChatStore+Steps.swift` | One change at a time for each message on its way: written with its exact envelope saved first, looked for after a whole read when iCloud did not say, moved, taken back or stopped, and what the user wants of it kept until iCloud has confirmed it |

extension ChatStore {
    private struct HeldBack: Error {}

    func begin(_ id: UUID) {
        guard inFlightSends[id] == nil, let row = outgoingSend(id), !row.awaitingContact else { return }
        if let until = row.retryAfter, until > Date() { return waitForCloud(until: until) }
        inFlightSends[id] = Task {
            await BackgroundTime.hold("NativeAgent send") { await step(id) }
            inFlightSends[id] = nil
            sendProgress[id] = nil
            settleOutgoing()
            advance()
        }
    }

    private func step(_ id: UUID) async {
        guard let send = outgoingSend(id), canDeliverQueuedSend(send) else { return }
        do {
            if send.pull != nil { return try await takeBack(send) }
            switch send.reached {
            case .waiting: try await write(id)
            case .leaving: try await look(for: send)
            case .accepted: try await move(send)
            case .taken: break
            }
        } catch is HeldBack {
        } catch {
            guard let current = outgoingSend(id), canDeliverQueuedSend(current) else { return }
            let until = DeviceSyncError.retryAfter(error).map { Date().addingTimeInterval($0) }
            let sending = send.pull == nil && (send.reached == .waiting || send.reached == .leaving)
            updateOutgoing(id) { row in
                row.retryAfter = until
                if sending, row.pull == nil { row.stop(OutgoingStop(error)) }
                if !sending, row.pull == send.pull { row.awaitingContact = true }
            }
            if sending { sendStopped(id, error) }
        }
    }

    private func going(_ id: UUID) throws -> OutgoingSend {
        guard let send = outgoingSend(id), send.stopped == nil, send.pull == nil, canDeliverQueuedSend(send) else { throw HeldBack() }
        return send
    }

    private func write(_ id: UUID) async throws {
        try await readBytes(id)
        let send = try going(id)
        let metadata = try PairedMacClient.chatSendMetadata(
            controls: send.controls, suppressRemoteUserAppend: send.suppressRemoteUserAppend,
            replacementAssistantMessageID: send.replacementAssistantMessageID, inHand: send.inHand)
        do {
            _ = try await iCloudBridge.shared.sendChatMessage(
                id: id.uuidString, text: send.text, handed: send.handed, sessionID: send.sessionID, metadata: metadata,
                attachments: try await OutgoingAttachments.checked(send.attachments), preparedMessage: send.preparedMessage,
                expectedPairing: send.pairingFingerprint, during: send.duringReply, pressed: send.createdAt,
                progress: { [weak self] done in Task { @MainActor in self?.carried(id, done) } },
                onPrepared: { [self] message in try await leave(id, with: message) })
        } catch {
            if !OutgoingStop(error).mayHaveArrived { updateOutgoing(id) { $0.reached = .waiting } }
            throw error
        }
        updateOutgoing(id) { row in
            if row.stopped?.cause != .user { row.stopped = nil }
        }
    }

    private func leave(_ id: UUID, with message: BridgeMessage) async throws {
        let before = try going(id).preparedMessage
        updateOutgoing(id) { row in
            row.preparedMessage = message
            row.reached = .leaving
        }
        do {
            try await checkpoint()
            _ = try going(id)
        } catch {
            updateOutgoing(id) { row in
                row.preparedMessage = before
                row.reached = .waiting
            }
            throw error
        }
    }

    private func look(for send: OutgoingSend) async throws {
        guard let session = Self.cleanSessionID(send.sessionID) else { return }
        try await PhoneHand.shared.read()
        guard let row = outgoingSend(send.id), canDeliverQueuedSend(row) else { return }
        guard PhoneHand.shared.isWhole else { throw DeviceSyncError.transient(message: "The conversation is still arriving.") }
        guard try PhoneHand.shared.became(send.id, in: session) == nil else { return }
        updateOutgoing(send.id) { $0.reached = .waiting }
    }

    private func move(_ send: OutgoingSend) async throws {
        guard let session = Self.cleanSessionID(send.sessionID) else { return }
        try await PhoneHand.shared.change(send.id, in: session, to: send.duringReply)
    }

    private func takeBack(_ send: OutgoingSend) async throws {
        guard let session = Self.cleanSessionID(send.sessionID) else { return }
        if send.reached == .taken { return try await stopTaken(send.id, in: session) }
        if try await PhoneHand.shared.takeBack(send.id, sent: send.preparedMessage, in: session) {
            wasTakenBack(send.id)
        }
    }

    private func stopTaken(_ id: UUID, in session: String) async throws {
        do {
            _ = try await iCloudSyncEngine.shared.cancelChat(sessionId: session, source: "ios_icloud", sourceKey: nil, runIDs: [id.uuidString])
        } catch SyncError.macRejected {}
        updateOutgoing(id) { row in
            row.pull = nil
            row.stopped = nil
        }
    }

    private func wasTakenBack(_ id: UUID) {
        guard let send = outgoingSend(id), let pull = send.pull else { return }
        guard pull != .away else { return removeOutgoing(id) }
        let spoken = withdrawRun(id)
        let row = send.anew()
        if pull == .again { ownRuns[row.id.uuidString] = spoken }
        noteReleased(id.uuidString)
        updateOutgoing(id) { $0 = row }
    }

    private func carried(_ id: UUID, _ done: Double) {
        guard inFlightSends[id] != nil, let send = outgoingSend(id), !send.attachments.isEmpty else { return }
        let percent = min(100, Int(done * 10) * 10)
        if sendProgress[id] != percent { sendProgress[id] = percent }
    }

    private func sendStopped(_ id: UUID, _ error: any Error) {
        guard let send = outgoingSend(id), send.pull == nil, let stop = send.stopped, needsUser(stop) else { return }
        NSLog("[NativeAgentMobile] send %@ stopped: %@", id.uuidString, error.localizedDescription)
        if isInSelectedConversation(send), stop.cause != .user {
            let notice = PhoneNoticeCauses.shared.noted(stop.notice, cause: error.localizedDescription)
            if !stop.mayHaveArrived, !stop.isCloudBlock { errorBanner = notice }
        }
    }

    func readBytes(_ id: UUID) async throws {
        guard let send = outgoingSend(id), send.lacksBytes else { return }
        let filled = try await Task.detached(priority: .userInitiated) { try OutgoingAttachments.filled(send) }.value
        updateOutgoing(id) { row in
            row.attachments = filled.attachments
            row.preparedMessage = filled.preparedMessage
        }
    }
}
