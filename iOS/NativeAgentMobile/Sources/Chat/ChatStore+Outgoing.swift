import Foundation
import NativeAgentShared
// Blueprint: | `ChatStore+Outgoing.swift` | What becomes of each message the user wrote here: what stopped one and starts it again, how far it got by its own record, and what the user wants of it |

extension ChatStore {
    var currentPairing: String? { iCloudSyncEngine.shared.pairingFingerprint }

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

    func canDeliverQueuedSend(_ queued: OutgoingSend) -> Bool { queued.pairingFingerprint == currentPairing }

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

    func isBehindAnswer(_ send: OutgoingSend) -> Bool {
        send.isBehind && send.reached != .taken && isLoading
    }

    var queuedSendsForSelectedSession: [OutgoingSend] {
        let here = outgoing.filter { $0.pull != .away && $0.reached != .taken && isInSelectedConversation($0) && !belongsElsewhere($0) }
        return here.filter { send in send.stopped.map(needsUser) == true || isBehindAnswer(send) }
            + outgoing.filter { $0.pull != .away && belongsElsewhere($0) }
    }

    func queueActionTitle(for send: OutgoingSend) -> String {
        if belongsElsewhere(send) { return "Send to this Mac as new" }
        return isLoading && send.attachments.isEmpty && send.inHand == nil ? "Add to this answer" : "Send now"
    }

    func queueLine(for send: OutgoingSend, wait: MacWait?) -> String? {
        if send.pull == .aside { return "I’m checking whether I can take this back." }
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
        guard let pairing = currentPairing else { return }
        if let restorationTask {
            Task {
                await restorationTask.value
                guard currentPairing == pairing else { return }
                outgoingCauseEnded(signal)
            }
            return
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
            settleOutgoing()
            advance()
        }
        cloudRest = (date, wake)
    }

    func settleOutgoing() {
        guard isRestored, !outgoing.isEmpty else { return }
        var rows: [OutgoingSend] = [], owing: [UUID] = [], isChanged = false
        for send in outgoing {
            guard canDeliverQueuedSend(send), inFlightSends[send.id] == nil else {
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
            if row.reached != send.reached || row.stopped != send.stopped || row.pull != send.pull { isChanged = true }
        }
        if isChanged { outgoing = rows }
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
        let standing = PhoneHand.shared.standing, piece: ConversationPiece?
        if send.pull != nil, standing != .here { return (send, false) }
        do { piece = try PhoneHand.shared.became(send.id, in: session) }
        catch { return (send, false) }
        guard let piece else {
            guard standing == .here else { return (send, false) }
            if send.pull != nil { return (send, true) }
            if send.reached == .taken { return (nil, false) }
            if send.reached == .accepted { row.reached = .leaving }
            return (row, false)
        }
        guard let asked = piece.asked, asked.isOpen, !asked.isSaved || send.pull == .aside else { return (nil, false) }
        if asked.isUntaken {
            row.reached = .accepted
            if send.pull == nil { row.stopped = nil }
            return (row, send.pull != nil || asked.during ?? .waits != send.duringReply)
        }
        row.reached = .taken
        guard send.pull != .aside else { return (row, true) }
        if send.pull == .away, isInSelectedConversation(send) { errorBanner = "I had already begun on that message." }
        row.pull = nil
        row.stopped = nil
        return (row, false)
    }

    func setDownWaiting(in sessionID: String?) {
        let key = queueSessionKey(sessionID)
        outgoing = outgoing.map { send in
            guard send.reached != .taken, !send.isHeldBack, queueSessionKey(send.sessionID) == key, canDeliverQueuedSend(send),
                  send.stopped?.cause != .content, send.stopped?.cause != .mac else { return send }
            var row = send
            row.stopped = OutgoingStop(cause: .user, detail: send.stopped?.cause == .user ? send.stopped?.detail : nil)
            row.pull = send.mayBeInCloud || inFlightSends[send.id] != nil ? .aside : nil
            row.awaitingContact = false
            return row
        }
        settleOutgoing()
    }

    func removeQueuedSend(_ id: UUID) {
        guard let send = outgoingSend(id), send.reached != .taken else { return }
        guard send.mayBeInCloud || inFlightSends[id] != nil, canDeliverQueuedSend(send) else { return removeOutgoing(id) }
        voiceLine?.stopAnswer(for: id.uuidString)
        updateOutgoing(id) { $0.pull = .away; $0.awaitingContact = false }
        settleOutgoing()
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
