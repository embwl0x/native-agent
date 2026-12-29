import Foundation
import NativeAgentShared
// Blueprint: | `ChatStore+Outgoing.swift` | What becomes of each message the user wrote here: what stopped one and starts it again, how far it got by its own record, and what the user wants of it |

extension ChatStore {
    func outgoingSend(_ id: UUID) -> OutgoingSend? { outgoing.first { $0.id == id } }

    func outgoingSend(_ run: String) -> OutgoingSend? { UUID(uuidString: run).flatMap { outgoingSend($0) } }

    func updateOutgoing(_ id: UUID, _ change: (inout OutgoingSend) -> Void) {
        guard let index = outgoing.firstIndex(where: { $0.id == id }) else { return }
        change(&outgoing[index])
    }

    @discardableResult
    func withdrawRun(_ id: UUID) -> Bool? {
        let run = id.uuidString
        guard let spoken = ownRuns.removeValue(forKey: run) else { return nil }
        if spoken { voiceLine?.stopAnswer(for: run) }
        return spoken
    }

    func removeOutgoing(_ id: UUID) {
        guard outgoing.contains(where: { $0.id == id }) else { return }
        withdrawRun(id)
        noteReleased(id.uuidString)
        sendProgress[id] = nil
        outgoing.removeAll { $0.id == id }
    }

    var queuedSends: [OutgoingSend] { outgoing.filter { ($0.reached == .waiting || $0.reached == .leaving) && $0.pull == nil } }

    var unsettledHere: [OutgoingSend] {
        outgoing.filter { $0.pull == nil && isInSelectedConversation($0) && ($0.reached != .taken || canDeliverQueuedSend($0)) }
    }

    func canDeliverQueuedSend(_ queued: OutgoingSend) -> Bool {
        iCloudSyncEngine.shared.pairingStore?.repairPaused != true && waitingForRepairRead != queued.pairingFingerprint
            && queued.pairingFingerprint == currentPairing
    }

    func belongsElsewhere(_ queued: OutgoingSend) -> Bool {
        currentPairing.map { $0 != queued.pairingFingerprint } ?? false
    }

    func isInSelectedConversation(_ send: OutgoingSend) -> Bool {
        queueSessionKey(send.sessionID) == queueSessionKey(selectedSessionID)
    }

    func needsUser(_ stop: OutgoingStop) -> Bool {
        switch stop.cause {
        case .connection, .conversation: false
        default: true
        }
    }

    var queuedSendsForSelectedSession: [OutgoingSend] {
        outgoing.filter { send in
            guard belongsElsewhere(send) || isInSelectedConversation(send) else { return false }
            return send.withdrawal != nil || send.isHeldBack || belongsElsewhere(send)
                || (send.reached != .taken && (send.stopped.map(needsUser) == true || send.waitsItsTurn))
        }.sorted { ($0.withdrawal != nil) && $1.withdrawal == nil }
    }

    func queueActionTitle(for send: OutgoingSend) -> String {
        if belongsElsewhere(send) { return "Send to this Mac as new" }
        return isLoading && send.attachments.isEmpty && send.inHand == nil ? "Add to this answer" : "Send now"
    }

    func queueLine(for send: OutgoingSend, wait: MacWait?) -> String? {
        if send.withdrawal == .failed {
            let change = send.pull == .away ? "the removal" : "Stop"
            return "I couldn’t save \(change). This message could still send if the app restarts."
        }
        if send.withdrawal == .saving { return "I’m saving this change on your \(PhoneDevice.name)." }
        if send.isHeldBack { return send.awaitingContact ? "I’ll check again when I can reach iCloud." : nil }
        if !belongsElsewhere(send) {
            if let stop = send.stopped, needsUser(stop) { return stop.line }
            guard let wait, send.pull == nil else { return nil }
            return OwnMessageState.waiting(wait, saved: send.isKept).line
        }
        return send.pairingFingerprint.isEmpty
            ? "I don't know which Mac this was for. Send it to this one as a new message, or remove it."
            : "Saved from an earlier pairing. It won't go to this Mac unless you send it as a new message."
    }

    func outgoingCauseEnded(_ signal: OutgoingSignal) {
        if signal == .path || signal == .contact || signal == .account { iCloudSyncEngine.shared.resumeStops() }
        guard let pairing = currentPairing else { return }
        if let restorationTask {
            Task {
                await restorationTask.value
                guard currentPairing == pairing else { return }
                outgoingCauseEnded(signal)
            }
            return
        }
        if waitingForRepairRead == pairing, PhoneHand.shared.standing == .here, PhoneHand.shared.isWhole,
           signal == .contact || signal == .conversation {
            waitingForRepairRead = nil
            outgoingCauseEnded(.pairing)
            scheduleQueuedSendDrain()
        }
        if signal == .account {
            guard iCloudBridge.shared.accountFailure == nil, outgoing.contains(where: { $0.stopped?.cause == .account }) else { return }
        }
        var rows = outgoing
        var changed = false
        for i in rows.indices where canDeliverQueuedSend(rows[i]) {
            if let stop = rows[i].stopped, signal.ends(stop.cause) {
                rows[i].stopped = nil
                changed = true
            }
            if rows[i].awaitingContact, signal.ends(.connection) {
                rows[i].awaitingContact = false
                changed = true
            }
        }
        if changed { outgoing = rows }
        settleOutgoing()
    }

    func waitForCloud(until date: Date) {
        if let cloudRest, cloudRest.until <= date { return }
        cloudRest?.wake.cancel()
        let wake = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, date.timeIntervalSinceNow))) }
            catch { return }
            guard let self, !Task.isCancelled else { return }
            cloudRest = nil
            iCloudSyncEngine.shared.resumeStops()
            settleOutgoing()
            advance()
        }
        cloudRest = (date, wake)
    }

    func settleOutgoing() {
        guard isRestored, !outgoing.isEmpty else { return }
        var rows: [OutgoingSend] = [], owing: [UUID] = [], isChanged = false
        for send in outgoing {
            guard send.withdrawal == nil, canDeliverQueuedSend(send), inFlightSends[send.id] == nil else {
                rows.append(send)
                continue
            }
            let (row, owesStep) = settled(send)
            guard let row else {
                isChanged = true
                noteReleased(send.id.uuidString)
                continue
            }
            rows.append(row)
            if owesStep { owing.append(row.id) }
            if row.reached != send.reached || row.stopped != send.stopped || row.pull != send.pull
                || row.awaitingContact != send.awaitingContact { isChanged = true }
        }
        if isChanged {
            outgoing = rows
            if errorBanner == Self.stopping, !isLoading, takenHere.isEmpty, !rows.contains(where: { $0.pull == .aside && isInSelectedConversation($0) }) {
                errorBanner = nil
            }
        }
        for id in owing { begin(id) }
    }

    private func settled(_ send: OutgoingSend) -> (row: OutgoingSend?, owesStep: Bool) {
        var row = send
        guard send.mayBeInCloud, let session = Self.cleanSessionID(send.sessionID) else {
            if send.pull == .away {
                withdrawRun(send.id)
                return (nil, false)
            }
            row.pull = nil
            return (row, false)
        }
        let hand = PhoneHand.shared
        if send.pull != nil, hand.standing != .here { return (send, false) }
        guard let state = try? hand.messageState(send.id, in: session) else { return (send, false) }
        let piece: ConversationPiece
        switch state {
        case .present(let current): piece = current
        case .marked:
            row.reached = .marked
            if row.pull == nil { row.pull = .aside; row.stopped = OutgoingStop(cause: .user) }
            row.awaitingContact = false
            return (row, false)
        case .absent:
            guard hand.standing == .here else { return (send, false) }
            if send.reached == .marked {
                guard hand.isWhole else { return (send, false) }
                if send.pull != .again { withdrawRun(send.id) }
                guard send.pull != .away else { return (nil, false) }
                if send.pull == .again {
                    let fresh = send.anew()
                    ownRuns[fresh.id.uuidString] = withdrawRun(send.id)
                    noteReleased(send.id.uuidString)
                    return (fresh, false)
                }
                row.withdrawn = true
                row.preparedMessage = nil
                row.pull = nil
                row.awaitingContact = false
                row.reached = .waiting
                return (row, false)
            }
            if send.reached == .taken { return (send.pull == nil || hand.isWhole ? nil : send, false) }
            if send.pull != nil { return (send, true) }
            if send.reached == .accepted { row.reached = .leaving }
            return (row, false)
        }
        guard let asked = piece.asked else {
            guard piece.record == nil, piece.isUntaken else { return (nil, false) }
            row.reached = .accepted
            return (row, send.pull != nil)
        }
        if !asked.isOpen || (asked.isSaved && send.pull != .aside) {
            if isInSelectedConversation(send) {
                if send.pull == .away { errorBanner = "I had already begun on that message." }
                if send.pull == .aside, asked.ending == nil { errorBanner = "That message went through before Stop arrived." }
            }
            return (nil, false)
        }
        if asked.isUntaken {
            row.reached = .accepted
            if send.pull == nil { row.stopped = nil }
            return (row, send.pull != nil || asked.during ?? .waits != send.duringReply)
        }
        row.reached = .taken
        if send.pull == .aside {
            if !send.stopFiled, !send.awaitingContact {
                requestStop(in: session, runs: [send.id.uuidString], pairing: send.pairingFingerprint)
            }
            return (row, false)
        }
        if send.pull == .away, isInSelectedConversation(send) { errorBanner = "I had already begun on that message." }
        row.pull = nil
        row.stopped = nil
        return (row, false)
    }

    func setDownWaiting(in sessionID: String?) -> Set<String> {
        let key = queueSessionKey(sessionID)
        var runs = Set<String>()
        let pairing = currentPairing
        var rows = outgoing
        for i in rows.indices {
            let send = rows[i]
            guard !send.isHeldBack, send.withdrawal == nil, queueSessionKey(send.sessionID) == key,
                  send.pairingFingerprint == pairing, !send.isSetDown,
                  send.stopped?.cause != .content, send.stopped?.cause != .mac else { continue }
            rows[i].stopped = OutgoingStop(cause: .user)
            if send.preparing {
                rows[i].preparedMessage = nil
                rows[i].reached = .waiting
                rows[i].preparing = false
            } else if send.mayBeInCloud {
                rows[i].pull = .aside
                runs.insert(send.id.uuidString)
            }
            rows[i].savingWithdrawal()
        }
        if rows.contains(where: { $0.withdrawal == .saving }) { outgoing = rows }
        return runs
    }

    func removeQueuedSend(_ id: UUID) {
        guard let send = outgoingSend(id), send.reached != .taken, send.withdrawal == nil, !send.isHeldBack else { return }
        voiceLine?.stopAnswer(for: id.uuidString)
        let local = send.preparing || !send.mayBeInCloud || belongsElsewhere(send)
        if local { noteReleased(id.uuidString) }
        updateOutgoing(id) { row in
            if local {
                row.reached = .waiting
                row.preparedMessage = nil
                row.preparing = false
            }
            row.pull = .away
            row.savingWithdrawal()
        }
    }

    func isUnplaced(_ send: OutgoingSend) -> Bool { send.reached == .waiting && send.sessionID == nil && !belongsElsewhere(send) }

    func placeQueuedSends(in session: String) {
        guard outgoing.contains(where: { isUnplaced($0) }) else { return }
        outgoing = outgoing.map { send in
            guard isUnplaced(send) else { return send }
            var row = send
            row.sessionID = session
            return row
        }
    }
}
