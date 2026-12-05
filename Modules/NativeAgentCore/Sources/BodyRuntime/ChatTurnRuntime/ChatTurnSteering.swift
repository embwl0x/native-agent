import Synchronization
import Foundation
import NativeAgentCore
import MindCore
import NativeAgentShared
import os
import DeskCore
import SenseCore
// Blueprint: | `ChatTurnSteering.swift` | Open turns and waiting arrivals; joined-message evidence prevents guessed approval attribution |

/// Offer readable input to the generating round and its next boundary; never cancel or rewind an executing action.
/// Persist before delivery, then let the next admitted provider round read it.
/// An offer no turn reads stays with its arrival, which runs as its own door's turn when admission reaches it.
public actor ChatTurnSteering {
    public static let shared = ChatTurnSteering()

    public struct Offer: Sendable {
        public let arrival: TurnArrival
        public let turn: Turn
        public let reading: [LLMContentBlock]
        let waiter: ScopedWaiter
        /// A stopped round already saved its row, so no turn writes it again.
        var saved = false

        var blocksUnstarted: Bool {
            turn.originPrincipal == "person" && turn.peerSteering?.hasUnansweredEffectSources(dataRoot: turn.dataRoot) != true
        }

        var arrivalKind: WaitingArrival {
            if arrival.cardAnswer { return .cardAnswer }
            return turn.originPrincipal == "person" && arrival.row != .hidden ? .personMessage : .message
        }
    }

    enum Withdrawal: Error { case taken(TurnAdmission.Steered), withdrawn }

    private nonisolated let preparations = Mutex<[String: [(waiter: ScopedWaiter, offer: Offer?)]]>([:])

    nonisolated func beginPreparation(_ waiter: ScopedWaiter, in sessionId: String) {
        preparations.withLock { $0[sessionId, default: []].append((waiter, nil)) }
    }

    nonisolated func leavePreparation(_ waiter: ScopedWaiter, in sessionId: String) {
        preparations.withLock { line in
            line[sessionId]?.removeAll { $0.waiter === waiter }
            if line[sessionId]?.isEmpty == true { line[sessionId] = nil }
        }
    }

    func prepare(_ arrival: TurnArrival, turn: Turn, dataRoot: URL, waiter: ScopedWaiter, in sessionId: String) async {
        do {
            let input = try await SwiftNativeChatOrchestrationClient.turnAttachmentInput(
                message: arrival.words, attachments: arrival.attachments, dataRoot: dataRoot, runId: turn.run)
            try Task.checkCancellation()
            let text = arrival.row == .hidden || arrival.cardAnswer ? input.userMessage : Self.deliveryText(input.userMessage, turn: turn)
            let offer = Offer(arrival: arrival, turn: turn, reading: [.text(text)] + input.imageBlocks, waiter: waiter)
            preparations.withLock { line in
                if let i = line[sessionId]?.firstIndex(where: { $0.waiter === waiter }) { line[sessionId]?[i].offer = offer }
            }
        } catch {
            leavePreparation(waiter, in: sessionId)
            if error is CancellationError { waiter.resume() }
        }
        publishPrepared(in: sessionId)
    }

    private func publishPrepared(in sessionId: String) {
        let ready = preparations.withLock { line -> [Offer] in
            let ready = line[sessionId]?.prefix { $0.offer != nil }.compactMap(\.offer) ?? []
            line[sessionId]?.removeFirst(ready.count)
            if line[sessionId]?.isEmpty == true { line[sessionId] = nil }
            return ready
        }
        for offer in ready { post(offer, sessionId: sessionId) }
    }

    private var pending: [String: [Offer]] = [:]
    enum WaitingArrival: Sendable {
        case personMessage, cardAnswer, message

        var subject: String {
            switch self {
            case .personMessage: "message from the user"
            case .cardAnswer: "card answer"
            case .message: "message"
            }
        }
    }

    private struct Pending: Sendable {
        let boundary: Bool
        let arrival: WaitingArrival?
    }
    nonisolated private static let pendingSessions = Mutex<[String: Pending]>([:])
    nonisolated public static func hasPending(_ sessionId: String) -> Bool {
        pendingSessions.withLock { $0[sessionId]?.boundary == true }
    }
    nonisolated public static func hasPersonWaiting(_ sessionId: String) -> Bool {
        waitingArrival(sessionId) != nil
    }
    nonisolated static func waitingArrival(_ sessionId: String) -> WaitingArrival? {
        pendingSessions.withLock { $0[sessionId]?.arrival }
    }
    func waitingArrival(in sessionId: String) -> WaitingArrival? {
        guard let turn = open[sessionId] else { return nil }
        return pending[sessionId]?.first { turn.takes($0) && $0.blocksUnstarted }?.arrivalKind
    }
    /// Only an offer the open turn can read asks a running ability to hand back at its next step; reserved arrivals await their answer.
    private func syncPendingFlag(_ sessionId: String) {
        let readable = open[sessionId].map { turn in pending[sessionId]?.filter(turn.takes) ?? [] } ?? []
        let boundary = !readable.isEmpty
        let arrival = readable.first(where: \.blocksUnstarted)?.arrivalKind
        Self.pendingSessions.withLock {
            if boundary { $0[sessionId] = Pending(boundary: boundary, arrival: arrival) }
            else { $0.removeValue(forKey: sessionId) }
        }
    }
    private var reserved: [String: [Offer]] = [:]
    /// Replay owns these readings before their doors return to admission.
    private var replayed: [String: Set<String>] = [:]
    private var stoppedRestorations: [String: Set<String>] = [:]
    private var withdrawn: [UUID: Set<String>] = [:]

    func restoreReadings(_ runs: Set<String>, sessionId: String) {
        guard !runs.isEmpty else { return }
        replayed[sessionId] = runs
        open[sessionId]?.turn.peerSteering?.sealTaskElevations()
        open[sessionId]?.hasJoinedMessage = true
        let waiting = pending[sessionId] ?? []
        reserved[sessionId, default: []] += waiting.filter { runs.contains($0.turn.run) }
        pending[sessionId] = waiting.filter { !runs.contains($0.turn.run) }
        syncPendingFlag(sessionId)
    }

    func markReplayedDelivered(_ runs: Set<String>, sessionId: String) -> Bool {
        guard let turn = open[sessionId] else { return false }
        let delivered = runs.intersection(replayed[sessionId] ?? []).subtracting(withdrawn[turn.token] ?? []).subtracting(stoppedRestorations[sessionId] ?? [])
        answered.withLock { answers in
            for run in delivered { answers[run] = turn.steered(sessionId) }
        }
        for offer in reserved[sessionId] ?? [] where delivered.contains(offer.turn.run) { offer.waiter.resume() }
        replayed[sessionId]?.subtract(runs)
        stoppedRestorations[sessionId]?.subtract(runs)
        if stoppedRestorations[sessionId]?.isEmpty == true { stoppedRestorations[sessionId] = nil }
        reserved[sessionId]?.removeAll { runs.contains($0.turn.run) }
        if reserved[sessionId]?.isEmpty == true { reserved[sessionId] = nil }
        syncPendingFlag(sessionId)
        return true
    }
    private struct Listener {
        let token: UUID
        let edge: AsyncStream<Offer>.Continuation
    }
    private var listeners: [String: [UUID: Listener]] = [:]

    /// Subscribe and inspect waiting offers in the same actor turn, closing the read/subscribe gap.
    func arrivals(sessionId: String) -> AsyncStream<Offer> {
        let (stream, edge) = AsyncStream<Offer>.makeStream()
        guard let turn = open[sessionId] else { edge.finish(); return stream }
        let id = UUID()
        listeners[sessionId, default: [:]][id] = Listener(token: turn.token, edge: edge)
        edge.onTermination = { _ in Task { await self.removeListener(sessionId: sessionId, id: id) } }
        for offer in pending[sessionId] ?? [] where turn.takes(offer) { edge.yield(offer) }
        return stream
    }

    private func removeListener(sessionId: String, id: UUID) {
        listeners[sessionId]?.removeValue(forKey: id)
        if listeners[sessionId]?.isEmpty == true { listeners[sessionId] = nil }
    }

    /// A withdrawn or already-read offer cannot cut a later round from a buffered signal.
    func canHear(_ offer: Offer, sessionId: String, run: String) -> Bool {
        guard let turn = open[sessionId], turn.run == run, turn.takes(offer) else { return false }
        return pending[sessionId]?.contains { $0.turn.run == offer.turn.run } == true
    }
    private nonisolated let answered = Mutex<[String: TurnAdmission.Steered]>([:])
    nonisolated func takeAnswer(sessionId: String, run: String) -> TurnAdmission.Steered? {
        answered.withLock { answers in
            guard answers[run]?.sessionID == sessionId else { return nil }
            return answers.removeValue(forKey: run)
        }
    }
    public typealias Persister = @Sendable (String, Offer) async -> Bool

    enum OwnerAct: String, Sendable {
        case withdrawUnstarted = "turn.withdraw_unstarted"
        case stop = "turn.stop"
    }

    struct OpenTurn {
        let token: UUID
        let turnId: String
        let run: String
        let dataRoot: URL
        let door: ChatToolSessionContext.ReplyRoute?
        /// This turn's persister cannot be replaced by another door.
        let persist: Persister?
        let joined: (@Sendable (String) -> Void)?
        let helper: Bool
        let turn: Turn
        var withdrawalWriter: TurnCheckpointWriter?
        /// A joined arrival keeps its own row and door; the opener cannot stand for its authority.
        var hasJoinedMessage = false
        /// Arrivals whose row this turn could not save run alone, so they are not offered to its later rounds.
        var unsaved: Set<String> = []

        func steered(_ sessionId: String) -> TurnAdmission.Steered {
            TurnAdmission.Steered(sessionID: sessionId, turnID: turnId, runID: run, requestID: door?.correlationId)
        }

        func takes(_ offer: Offer) -> Bool {
            guard persist != nil, !helper, !unsaved.contains(offer.turn.run) else { return false }
            guard ChatTurnSteering.rootKey(offer.turn.dataRoot) == ChatTurnSteering.rootKey(dataRoot) else { return false }
            let from = offer.turn
            // Mac intents wait for their own turn; joining would inherit the opener's ask.
            guard from.envelope?.workIdentity != "intent:chat" else { return false }
            // Every arrival keeps its file ceiling, regardless of who sent it.
            guard turn.fileAccessCeiling.holds(from.fileAccessCeiling), from.originPrincipal == turn.originPrincipal else { return false }
            let held = PeerDataTaint.carried(turn: turn), incoming = PeerDataTaint.carried(turn: from)
            return held.elevated.isEmpty && incoming.elevated.isEmpty
                && Set(incoming.sources).isSubset(of: Set(held.sources))
        }
    }

    /// Token-match close against the open window so detached cleanup cannot close a newer turn.
    private var open: [String: OpenTurn] = [:]
    private var lastTurnActivityAt: [String: Date] = [:]
    /// Free-time owners read the actual open windows; transcript events cannot mirror turns because some messages are consumed without a turn.
    nonisolated private static let openRoots = Mutex<[String: OpenRoot]>([:])
    nonisolated private static let idleListeners = Mutex<[UUID: IdleListener]>([:])
    private struct OpenRoot: Sendable { let root: String; let helper: Bool }
    private struct IdleListener: Sendable { let root: String; let edge: AsyncStream<Void>.Continuation }
    private init() {}

    nonisolated static func rootKey(_ dataRoot: URL) -> String {
        dataRoot.standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// Signal the last window closing, since completion events may arrive while the turn still appears busy.
    nonisolated public static func idleEdges(dataRoot: URL) -> AsyncStream<Void> {
        let (stream, edge) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        idleListeners.withLock { $0[id] = IdleListener(root: rootKey(dataRoot), edge: edge) }
        edge.onTermination = { _ in ChatTurnSteering.idleListeners.withLock { _ = $0.removeValue(forKey: id) } }
        return stream
    }

    /// Register every turn so inline-card resume sees the same open window.
    @discardableResult
    public func openTurn(
        sessionId: String, turnId: String, dataRoot: URL, door: ChatToolSessionContext.ReplyRoute? = nil,
        persist: Persister? = nil, joined: (@Sendable (String) -> Void)? = nil,
        turn: Turn
    ) throws -> UUID? {
        guard !sessionId.isEmpty else { return nil }
        let helper = try SessionConversation.checkedIsHelper(sessionId, dataRoot: dataRoot)
        let token = turn.admissionToken ?? UUID()
        var opened = OpenTurn(token: token, turnId: turnId, run: turn.run, dataRoot: dataRoot, door: door, persist: persist, joined: joined,
                                   helper: helper, turn: turn)
        if let held = open[sessionId], held.turnId == turnId, held.run == turn.run, Self.rootKey(held.dataRoot) == Self.rootKey(dataRoot) {
            opened.hasJoinedMessage = held.hasJoinedMessage
            opened.withdrawalWriter = held.withdrawalWriter
        }
        open[sessionId] = opened
        Self.openRoots.withLock { $0[sessionId] = OpenRoot(root: Self.rootKey(dataRoot), helper: helper) }
        noteTurnActivity(for: dataRoot, at: Date())
        AgentOpened.shared.began(sessionId)
        syncPendingFlag(sessionId)
        return token
    }

    /// Close only this turn; offers its rounds read but never answered wait again, their rows saved.
    public func closeTurn(sessionId: String, token: UUID?) async {
        guard let token else { return }
        withdrawn[token] = nil
        guard let turn = open[sessionId], turn.token == token else { return }
        noteTurnActivity(for: turn.dataRoot, at: Date())
        open.removeValue(forKey: sessionId)
        replayed[sessionId] = nil
        if let held = listeners.removeValue(forKey: sessionId) { for listener in held.values { listener.edge.finish() } }
        Self.openRoots.withLock { _ = $0.removeValue(forKey: sessionId) }
        AgentOpened.shared.ended(sessionId, dataRoot: turn.dataRoot)
        if let unanswered = reserved.removeValue(forKey: sessionId), !unanswered.isEmpty {
            pending[sessionId] = unanswered + (pending[sessionId] ?? [])
        }
        syncPendingFlag(sessionId)
        guard !Self.hasOpenResidentTurn(dataRoot: turn.dataRoot) else { return }
        let root = Self.rootKey(turn.dataRoot)
        for listener in Self.idleListeners.withLock({ Array($0.values) }) where listener.root == root {
            listener.edge.yield()
        }
    }

    /// Card resume must check the open window so it cannot start a second narrator on the same transcript.
    public func isTurnOpen(sessionId: String) -> Bool {
        open[sessionId] != nil
    }

    /// A card can hand back only to the exact act that raised it.
    public func isTurnOpen(sessionId: String, turnID: String) -> Bool {
        open[sessionId]?.turnId == turnID
    }

    func bindWithdrawalWriter(_ writer: TurnCheckpointWriter, in sessionId: String, turn: Turn) {
        guard withdrawalOwner(in: .init(sessionId: sessionId, turnId: turn.id), run: turn.run, dataRoot: turn.dataRoot) != nil else { return }
        open[sessionId]?.withdrawalWriter = writer
    }

    private func withdrawalOwner(in identity: MacChatTurnIdentity, run: String, dataRoot: URL) -> OpenTurn? {
        guard let held = open[identity.sessionId], !held.helper, held.turnId == identity.turnId, held.run == run,
              Self.rootKey(held.dataRoot) == Self.rootKey(dataRoot) else { return nil }
        return held
    }

    func canWithdrawUnstarted(in identity: MacChatTurnIdentity, run: String, dataRoot: URL) async -> Bool {
        guard let writer = withdrawalOwner(in: identity, run: run, dataRoot: dataRoot)?.withdrawalWriter else { return false }
        return await writer.admitsWithdrawal
    }

    func withdrawUnstarted(in identity: MacChatTurnIdentity, run: String, dataRoot: URL) async throws -> Bool {
        try Task.checkCancellation()
        guard let writer = withdrawalOwner(in: identity, run: run, dataRoot: dataRoot)?.withdrawalWriter else { return false }
        return try await writer.withdrawUnstarted()
    }

    func withdrawsUnstarted(in sessionId: String, turn: Turn) async -> Bool {
        guard let writer = withdrawalOwner(in: .init(sessionId: sessionId, turnId: turn.id),
                                           run: turn.run, dataRoot: turn.dataRoot)?.withdrawalWriter else { return false }
        return await writer.withdrawsUnstarted
    }

    /// The run identifies the opener only while this exact open turn has read no other arrival.
    public func canAttributeApprovalToOpeningMessage(sessionId: String, turn: Turn, dataRoot: URL) -> Bool {
        guard let held = open[sessionId], held.turnId == turn.id, held.run == turn.run,
              Self.rootKey(held.dataRoot) == Self.rootKey(dataRoot) else { return false }
        return !held.hasJoinedMessage
    }

    /// Whether a turn of the agent's is open in this root; helper-owned loops are independent (classified when the turn opens).
    /// `besides`: the session asking — a run started from a turn is not held by that same turn.
    nonisolated public static func hasOpenResidentTurn(dataRoot: URL, besides session: String? = nil) -> Bool {
        let root = rootKey(dataRoot)
        return openRoots.withLock { $0.contains { $0.key != session && $0.value.root == root && !$0.value.helper } }
    }

    nonisolated public static func liveSessions(dataRoot: URL) -> [String] {
        let root = rootKey(dataRoot)
        return openRoots.withLock { $0.filter { $0.value.root == root && !$0.value.helper }.map(\.key).sorted() }
    }

    public func noteTurnActivity(for dataRoot: URL, at: Date) {
        let key = dataRoot.standardizedFileURL.path
        lastTurnActivityAt[key] = max(lastTurnActivityAt[key] ?? at, at)
    }

    public func turnActivityOrSeed(for dataRoot: URL, at: Date) -> Date {
        let key = dataRoot.standardizedFileURL.path
        if let known = lastTurnActivityAt[key] { return known }
        lastTurnActivityAt[key] = at
        return at
    }

    private func post(_ offer: Offer, sessionId: String) {
        if answered.withLock({ $0[offer.turn.run]?.sessionID == sessionId }) { offer.waiter.resume(); return }
        if replayed[sessionId]?.contains(offer.turn.run) == true {
            reserved[sessionId, default: []].append(offer)
            return
        }
        pending[sessionId, default: []].append(offer)
        syncPendingFlag(sessionId)
        if let turn = open[sessionId], turn.takes(offer), let held = listeners[sessionId] {
            for listener in held.values where listener.token == turn.token { listener.edge.yield(offer) }
        }
    }

    func withdraw(sessionId: String, run: String, waiter: ScopedWaiter? = nil, restored: Bool = false, reader: UUID? = nil) -> Withdrawal {
        if let waiter { leavePreparation(waiter, in: sessionId) }
        defer { if waiter != nil { publishPrepared(in: sessionId) } }
        if let steered = takeAnswer(sessionId: sessionId, run: run) { return .taken(steered) }
        if restored || replayed[sessionId]?.contains(run) == true { stoppedRestorations[sessionId, default: []].insert(run) }
        if let token = open[sessionId]?.token ?? reader { withdrawn[token, default: []].insert(run) }
        reserved[sessionId]?.removeAll { $0.turn.run == run }
        pending[sessionId]?.removeAll { $0.turn.run == run }
        if pending[sessionId]?.isEmpty == true { pending[sessionId] = nil }
        syncPendingFlag(sessionId)
        return .withdrawn
    }

    public func drain(sessionId: String, cancelFlagPath: URL? = nil) async throws -> [Offer] {
        guard !Task.isCancelled, !ChatCancelFlag.isRaised(cancelFlagPath),
              let turn = open[sessionId], let persist = turn.persist,
              let waiting = pending[sessionId] else {
            return []
        }
        let taken = waiting.filter(turn.takes)
        guard !taken.isEmpty, turn.turn.peerSteering?.sealTaskElevations(onlyIfUnelevated: true) == true else { return [] }
        let runs = Set(taken.map(\.turn.run))
        pending[sessionId] = waiting.filter { !runs.contains($0.turn.run) }
        // Reserve before saving so a withdrawal and the write cannot race.
        reserved[sessionId, default: []] += taken
        syncPendingFlag(sessionId)
        for offer in taken where !offer.saved {
            if Task.isCancelled || ChatCancelFlag.isRaised(cancelFlagPath) { return [] }
            guard reserved[sessionId]?.contains(where: { $0.turn.run == offer.turn.run }) == true else { continue }
            let committed = await persist(sessionId, offer)
            guard open[sessionId]?.token == turn.token else { return [] }
            guard let index = reserved[sessionId]?.firstIndex(where: { $0.turn.run == offer.turn.run }) else { continue }
            guard committed else {
                // Keep their order, including rows saved before this failure.
                open[sessionId]?.unsaved.insert(offer.turn.run)
                let failed = reserved[sessionId]?.filter { runs.contains($0.turn.run) } ?? []
                reserved[sessionId]?.removeAll { runs.contains($0.turn.run) }
                if reserved[sessionId]?.isEmpty == true { reserved[sessionId] = nil }
                pending[sessionId] = failed + (pending[sessionId] ?? [])
                syncPendingFlag(sessionId)
                if failed.contains(where: \.blocksUnstarted) {
                    throw ChatOrchestrationError.underlying("Arrival \(offer.turn.run) could not be saved for this turn; "
                        + "its door retains it. Proposed calls did not start. Inspect the arrival persistence failure before continuing.")
                }
                return []
            }
            reserved[sessionId]?[index].saved = true
        }
        guard !Task.isCancelled, !ChatCancelFlag.isRaised(cancelFlagPath),
              let heldOffers = reserved[sessionId], !heldOffers.isEmpty,
              var held = open[sessionId], held.token == turn.token else { return [] }
        let joined = heldOffers.filter { runs.contains($0.turn.run) && $0.saved && held.takes($0) }
        guard !joined.isEmpty else { return [] }
        if !held.hasJoinedMessage {
            held.hasJoinedMessage = true
            open[sessionId] = held
        }
        for offer in joined where offer.arrival.row != .hidden { held.joined?(offer.turn.run) }
        return joined
    }

    /// Delivered means a provider round carrying the offers produced output: this turn answers each arrival.
    public func markDelivered(_ offers: [Offer], sessionId: String) -> Bool {
        guard let turn = open[sessionId] else { return false }
        for offer in offers {
            guard let index = reserved[sessionId]?.firstIndex(where: { $0.turn.run == offer.turn.run }) else { continue }
            reserved[sessionId]?.remove(at: index)
            Self.retireCheckpoint(of: offer, sessionId: sessionId, dataRoot: turn.dataRoot)
            answered.withLock { $0[offer.turn.run] = turn.steered(sessionId) }
            offer.waiter.resume()
        }
        if reserved[sessionId]?.isEmpty == true { reserved[sessionId] = nil }
        syncPendingFlag(sessionId)
        return true
    }

    /// A read arrival's own saved checkpoint no longer stands for an unanswered message; one left behind would resume it at relaunch.
    nonisolated private static func retireCheckpoint(of offer: Offer, sessionId: String, dataRoot: URL) {
        do { try TurnCheckpoint.read(dataRoot: dataRoot, sessionId: sessionId, turnId: offer.turn.id)?.remove(dataRoot: dataRoot) }
        catch { nativeLog("[steering] arrival %@ checkpoint not retired: %@", offer.turn.id, error.localizedDescription) }
    }

    nonisolated static func deliveryText(_ text: String, turn: Turn) -> String {
        let who: String
        switch turn.originPrincipal {
        case "person": who = "The user"
        case "self": who = "You"
        case "agent:unknown": who = "An agent"
        default: who = turn.origin?.agent ?? turn.envelope?.agent ?? "An agent"
        }
        let door = turn.arrivalSurface(authorizing: turn.envelope?.surface ?? "chat")
        return "[\(who) sent this just now from \(door), while you were working:]\n" + text
    }
}
