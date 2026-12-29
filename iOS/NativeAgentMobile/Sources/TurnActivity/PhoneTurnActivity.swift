import Foundation
import NativeAgentShared
import Observation
// Blueprint: | `PhoneTurnActivity.swift` | What the agent is working on, as the Mac last said: the turns in each conversation and when each was last heard of |

@MainActor
@Observable
final class PhoneTurnActivity {
    static let shared = PhoneTurnActivity()
    private(set) var work: [String: MobileWorkActivity] = [:]
    var workCorrelations: [String: Set<String>] = [:]
    private var turnSessions: TurnSessionsFace?
    private var workPairing: String?
    @ObservationIgnored private var unresolvedWork: Set<String> = []
    @ObservationIgnored private var workReconciliationTask: Task<Void, Never>?
    @ObservationIgnored private var workReconciliationIDs: Set<String> = []

    private init() {}

    struct Display {
        var line: String?
        var operation: MessageViewpoint.Operation?
        var working = false
        var elsewhere: [TurnSessionsFace.Movement] = []
        var expires: Date?

        mutating func stale(_ heard: Date, at now: Date) -> String? {
            let end = heard.addingTimeInterval(MobileWorkActivity.holds)
            if end <= now { return MobileWorkActivity.lastHeard(heard) }
            expires = min(expires ?? end, end)
            return nil
        }
    }

    private var displayTime: Date {
        access(keyPath: \.displayTime)
        return .now
    }

    func display(for client: PairedMacClient) -> Display {
        let session = ChatStore.shared.shownConversation ?? ""
        let shelf = ConversationShelf.shared
        let runs: Set<String> = session.isEmpty ? [] : shelf.openRuns(session)
        var result = Display()
        guard !runs.isEmpty || turnSessions?.movements?.isEmpty == false else { return result }
        let now = displayTime
        let paired = workPairing != nil && workPairing == activityPushPairing
        let connection = client.connection
        let away = connection.holds ? nil : client.line
        let movements = paired ? turnSessions?.movements(outside: session) : nil
        for movement in movements ?? [] {
            let row = work["turn:" + movement.identity.turnId]
            if row?.content.state.isTerminal == true { continue }
            let stale = row.flatMap { result.stale($0.content.updatedAt, at: now) }
            if let line = away ?? stale {
                result.elsewhere.append(.init(identity: movement.identity, runID: movement.runID, title: movement.title, line: line, isMoving: false))
            } else {
                result.elsewhere.append(movement)
            }
        }
        guard !runs.isEmpty else { return result }
        let room = shelf.room(session)
        let live = room.messages.last(where: \.isStreaming).flatMap { room.growing[$0.id] }
        let rows = paired ? work.values.filter { $0.sessionID == session } : []
        let asked = (live.map { [$0.run] } ?? runs.sorted()).map { run -> (row: MobileWorkActivity?, taken: Date?) in
            let row = rows.filter { workCorrelations[$0.id]?.contains(run) == true }.max { $0.content.updatedAt < $1.content.updatedAt }
            return (row: row, taken: room.asked[run]?.taken)
        }
        let (row, taken) = asked.max {
            func rank(_ run: (row: MobileWorkActivity?, taken: Date?)) -> (Int, Date) {
                (run.row?.content.state.isTerminal == true ? 0 : 1, max(run.row?.content.updatedAt ?? .distantPast, run.taken ?? .distantPast))
            }
            return rank($0) < rank($1)
        } ?? (nil, nil)
        let heard = [live?.at, taken, row?.content.updatedAt].compactMap { $0 }.max()
        if let away { result.line = away }
        else if let row, row.content.state.isTerminal { result.line = row.content.status }
        else if let heard, let stale = result.stale(heard, at: now) { result.line = stale }
        else if heard == nil { result.line = "Waiting to hear from your Mac" }
        else if let row, row.content.updatedAt == heard, [.waiting, .blocked, .unknown].contains(row.content.state) {
            result.line = row.content.state == .unknown ? "Waiting to hear from your Mac" : live?.line?.trimmedNonEmpty ?? "Waiting"
        } else {
            result.line = live?.line?.trimmedNonEmpty ?? "Working on it"
            if let live, live.line?.trimmedNonEmpty != nil, let id = live.invocation {
                result.operation = .init(run: live.run, invocation: id)
            }
            result.working = true
        }
        return result
    }

    func refreshDisplay(at end: Date?) async {
        guard let end else { return }
        do { try await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow))) }
        catch { return }
        withMutation(keyPath: \.displayTime) {}
    }

    private var activityPairing: String? { AgentNameCache.fingerprint(iCloudBridge.shared.pairingSecretForPhoneRequests) }

    var activityPushPairing: String? {
        guard let secret = iCloudBridge.shared.pairingSecretForPhoneRequests else { return nil }
        return SHA256Hex.of(utf8: secret.base64EncodedString())
    }

    func receive(_ snapshot: MobileWorkActivitySnapshot) {
        guard activityPairing != nil, snapshot.pairingFingerprint == activityPushPairing else { return }
        adoptWorkPairing(snapshot.pairingFingerprint)
        if let turnSessions = snapshot.turnSessions, turnSessions != self.turnSessions { self.turnSessions = turnSessions }
        if let unavailable = snapshot.unavailable {
            note("Work state is unavailable: \(unavailable)")
            return
        }
        for row in snapshot.activities { accept(row) }
        let ids = Set(snapshot.activities.map(\.id))
        let correlations = Dictionary((snapshot.experiences ?? []).filter { ids.contains("turn:" + $0.id) }.map {
            ("turn:" + $0.id, Set($0.evidence.filter { $0.source == "correlation" || $0.source == "run" }.map(\.id)))
        }, uniquingKeysWith: { $0.union($1) })
        workCorrelations.merge(correlations) { _, current in current }
        reconcileWork(unsettledWork.subtracting(ids).subtracting(unresolvedWork))
    }

    func resume() {
        unresolvedWork.removeAll()
        adoptWorkPairing(activityPushPairing)
        reconcileWork(unsettledWork)
    }

    private func adoptWorkPairing(_ pairing: String?) {
        guard workPairing != pairing else { return }
        workReconciliationTask?.cancel()
        workReconciliationIDs.removeAll()
        unresolvedWork.removeAll()
        work.removeAll()
        workCorrelations = [:]
        turnSessions = nil
        workPairing = pairing
    }

    private var unsettledWork: Set<String> { Set(work.values.filter { !$0.content.state.isTerminal }.map(\.id)) }

    private func accept(_ row: MobileWorkActivity) {
        guard let sequence = row.content.sequence else {
            note("Work state has no event sequence for \(row.id).")
            return
        }
        if let current = work[row.id]?.content.sequence, sequence < current { return }
        if work[row.id] != row { work[row.id] = row }
    }

    private func reconcileWork(_ ids: Set<String>) {
        guard let pairing = activityPairing, !ids.isEmpty else { return }
        workReconciliationIDs.formUnion(ids)
        guard workReconciliationTask == nil else { return }
        workReconciliationTask = Task {
            defer {
                workReconciliationTask = nil
                if activityPairing != pairing { reconcileWork(unsettledWork) }
            }
            do {
                while !workReconciliationIDs.isEmpty {
                    try Task.checkCancellation()
                    guard activityPairing == pairing else { return }
                    let batch = Array(workReconciliationIDs.sorted().prefix(64))
                    workReconciliationIDs.subtract(batch)
                    try await settle(batch, pairing: pairing)
                }
            } catch is CancellationError {
                return
            } catch {
                note("Work state could not be reconciled: \(error.localizedDescription)")
            }
        }
    }

    private func settle(_ batch: [String], pairing: String) async throws {
        let payload = String(decoding: try JSONEncoder().encode(batch), as: UTF8.self)
        let sync = iCloudSyncEngine.shared
        let response = try sync.requireSuccessfulActionResponse(await sync.sendActionAndWait(
            InboxAction.make(action: "workActivityState", payload: ["workIds": payload])))
        guard let encoded = response["activities"] else {
            throw SyncError.persistence("The Mac work response has no activity evidence.")
        }
        let rows = try await Task.detached(priority: .utility) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode([MobileWorkActivity].self, from: Data(encoded.utf8))
        }.value
        try Task.checkCancellation()
        guard activityPairing == pairing else { return }
        let unresolved = try response["unresolved"].map {
            try JSONDecoder().decode([String: String].self, from: Data($0.utf8))
        } ?? [:]
        guard (rows.map(\.id) + unresolved.keys).sorted() == batch else {
            throw SyncError.persistence("The Mac work response does not match the requested activities.")
        }
        for row in rows { accept(row) }
        unresolvedWork.formUnion(unresolved.keys)
        if let reason = unresolved.values.sorted().first {
            note("The Mac could not say how \(unresolved.count) earlier turns ended: \(reason)")
        }
    }

    private func note(_ cause: String) {
        PhoneNoticeCauses.shared.noted("What I'm working on may show late on this \(PhoneDevice.name).", cause: cause)
    }
}
