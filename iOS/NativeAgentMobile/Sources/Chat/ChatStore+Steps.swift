import Foundation
import NativeAgentShared
// Blueprint: | `ChatStore+Steps.swift` | One change at a time for each message on its way: written with its exact envelope saved first, looked for after a whole read when iCloud did not say, moved, taken back or stopped, and what the user wants of it kept until iCloud has confirmed it |

extension ChatStore {
    private struct HeldBack: Error {}

    func begin(_ id: UUID) {
        guard inFlightSends[id] == nil, let row = outgoingSend(id), row.withdrawal == nil, !row.awaitingContact else { return }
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
        guard let send = outgoingSend(id), send.withdrawal == nil, canDeliverQueuedSend(send) else { return }
        do {
            if send.pull != nil { return try await takeBack(send) }
            switch send.reached {
            case .waiting: try await write(id)
            case .leaving: try await look(for: send)
            case .accepted: try await move(send)
            case .taken, .marked: break
            }
        } catch is HeldBack {
        } catch {
            guard let current = outgoingSend(id), current.withdrawal == nil, canDeliverQueuedSend(current) else { return }
            let until = DeviceSyncError.retryAfter(error).map { Date().addingTimeInterval($0) }
            let sending = send.pull == nil && (send.reached == .waiting || send.reached == .leaving)
            updateOutgoing(id) { row in
                if error is OutgoingAttachments.Unreadable { row.missingFile = true }
                row.retryAfter = until
                if sending, row.pull == nil { row.stop(OutgoingStop(error)) }
                if !sending, row.pull == send.pull { row.awaitingContact = true }
            }
            if sending { sendStopped(id, error) }
        }
    }

    private func going(_ id: UUID) throws -> OutgoingSend {
        guard let send = outgoingSend(id), send.withdrawal == nil, send.stopped == nil, send.pull == nil, canDeliverQueuedSend(send) else { throw HeldBack() }
        return send
    }

    private func write(_ id: UUID) async throws {
        var send = try going(id)
        if !send.attachments.isEmpty || send.preparedMessage?.attachments?.isEmpty == false {
            send = try await OutgoingAttachments.filled(send)
            _ = try going(id)
        }
        var metadata = try PairedMacClient.chatSendMetadata(
            controls: send.controls, suppressRemoteUserAppend: send.suppressRemoteUserAppend,
            replacementAssistantMessageID: send.replacementAssistantMessageID, inHand: send.inHand)
        try send.viewpoint?.send(in: &metadata)
        do {
            _ = try await iCloudBridge.shared.sendChatMessage(
                id: id.uuidString, text: send.text, handed: send.handed, sessionID: send.sessionID, metadata: metadata,
                attachments: try await OutgoingAttachments.checked(send.attachments), preparedMessage: send.preparedMessage,
                expectedPairing: send.pairingFingerprint, during: send.duringReply, pressed: send.createdAt,
                progress: { [weak self] done in Task { @MainActor in self?.carried(id, done) } },
                onPrepared: { [self] message in try await leave(id, with: message) })
        } catch {
            if !OutgoingStop(error).mayHaveArrived, outgoingSend(id)?.pull == nil { updateOutgoing(id) { $0.reached = .waiting } }
            throw error
        }
        if let stopped = outgoingSend(id)?.stopped, stopped.cause != .user { updateOutgoing(id) { $0.stopped = nil } }
    }

    private func leave(_ id: UUID, with message: BridgeMessage) async throws {
        let before = try going(id).preparedMessage
        updateOutgoing(id) { row in
            row.preparedMessage = message.carrying(message.attachments?.map(\.withoutBytes))
            row.missingFile = false
            row.preparing = before == nil
            row.reached = .leaving
        }
        do {
            try await checkpoint()
            _ = try going(id)
            if outgoingSend(id)?.preparing == true { updateOutgoing(id) { $0.preparing = false } }
        } catch {
            guard outgoingSend(id)?.pull == nil, outgoingSend(id)?.stopped == nil else { throw HeldBack() }
            updateOutgoing(id) { row in
                row.preparing = false
                row.preparedMessage = before
                row.reached = .waiting
            }
            throw error
        }
    }

    private func look(for send: OutgoingSend) async throws {
        guard let session = Self.cleanSessionID(send.sessionID) else { return }
        try await PhoneHand.shared.read()
        guard let row = outgoingSend(send.id), row.pull == nil, canDeliverQueuedSend(row) else { return }
        guard PhoneHand.shared.isWhole else { throw DeviceSyncError.transient(message: "The conversation is still arriving.") }
        guard case .absent = try PhoneHand.shared.messageState(send.id, in: session) else { return }
        updateOutgoing(send.id) { $0.reached = .waiting }
    }

    private func move(_ send: OutgoingSend) async throws {
        guard let session = Self.cleanSessionID(send.sessionID) else { return }
        _ = try await PhoneHand.shared.change(send.id, in: session, to: .during(send.duringReply))
    }

    private func takeBack(_ send: OutgoingSend) async throws {
        guard let session = Self.cleanSessionID(send.sessionID) else { return }
        guard send.reached != .taken else { return }
        switch try await PhoneHand.shared.change(send.id, in: session, to: .takeBack(send.preparedMessage)) {
        case .withdrawn: wasTakenBack(send.id)
        case .marked: updateOutgoing(send.id) { $0.reached = .marked }
        case .absent: throw ZoneFailure.gone
        case .taken: updateOutgoing(send.id) { $0.reached = .taken }
        case .moved: throw ZoneFailure.changed
        }
    }

    private func wasTakenBack(_ id: UUID) {
        guard let send = outgoingSend(id), let pull = send.pull else { return }
        guard pull != .away else { return removeOutgoing(id) }
        if errorBanner == Self.stopping, isInSelectedConversation(send), !isLoading, takenHere.isEmpty { errorBanner = nil }
        let spoken = withdrawRun(id)
        if pull == .again {
            let fresh = send.anew()
            ownRuns[fresh.id.uuidString] = spoken
            noteReleased(id.uuidString)
            updateOutgoing(id) { $0 = fresh }
        } else {
            updateOutgoing(id) { row in
                row.withdrawn = true
                row.reached = .waiting
                row.preparedMessage = nil
                row.pull = nil
                row.awaitingContact = false
            }
        }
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
}
