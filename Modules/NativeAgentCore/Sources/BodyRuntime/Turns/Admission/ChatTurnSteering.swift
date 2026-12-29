import Synchronization
import Foundation
import NativeAgentCore
import MindCore
import NativeAgentShared
import os
import DeskCore
import SenseCore
// Blueprint: | `ChatTurnSteering.swift` | Open turns and waiting arrivals; joined-message evidence prevents guessed approval attribution |

public actor ChatTurnSteering {
    public static let shared = ChatTurnSteering()

    struct Reading: Codable, Sendable {
        var text: String
        let attachments: [MultimodalAttachment]
        let spot: TurnRunner.PictureSpot?

        func blocks(for reader: Turn) async throws -> [LLMContentBlock] {
            let pictures = try await TurnRunner.attachmentPictures(attachments, spot: spot, turn: reader,
                limit: reader.admittedPictureLimit, dataRoot: reader.dataRoot)
            let words = ([text] + pictures.notes.map(\.shown)).joined(separator: "\n\n")
            return [.text(words)] + pictures.blocks
        }
    }

    public struct Offer: Sendable {
        public let arrival: TurnArrival
        public let turn: Turn
        var reading: Reading
        let document: SettledDocuments.Document?
        let waiter: ScopedWaiter
        var saved = false

        var work: MindStream.WorkReturn? {
            guard let work = turn[MindStream.WorkReturn.self], work.batch.deliveryID == turn.rows.codexCompletion?.deliveryId,
                  turn.run == CausalTransitionEvidence.opaqueIdentity(work.batch.deliveryID) else { return nil }
            return work
        }
        var batchID: String? { work?.batch.deliveryID ?? MindStream.boundThoughtID(turn) }

        var blocksUnstarted: Bool {
            turn.originPrincipal == "person" && turn.peerSteering?.hasUnansweredEffectSources(dataRoot: turn.dataRoot) != true
        }

        var arrivalKind: WaitingArrival {
            if arrival.cardAnswer { return .cardAnswer }
            return turn.originPrincipal == "person" && arrival.row != .hidden ? .personMessage : .message
        }
    }

    enum Withdrawal: Error { case taken(TurnAdmission.Steered), withdrawn }
    struct Unconfirmed: LocalizedError {
        let cause: any Error
        var errorDescription: String? { cause.localizedDescription }
    }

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
            let input = try await TurnRunner.attachmentWords(turn: turn, message: arrival.words, attachments: arrival.attachments,
                dataRoot: dataRoot, runId: turn.run, beside: turn.beside)
            try Task.checkCancellation()
            let document = arrival.row == .hidden ? nil
                : input.settledMessage.map { SettledDocuments.Document(runID: turn.run, whole: input.userMessage, short: $0) }
            let reading = Reading(text: input.userMessage, attachments: arrival.attachments, spot: TurnRunner.PictureSpot(turn.rows.inHand ?? turn.rows.hiddenInput?.inHand))
            let offer = Offer(arrival: arrival, turn: turn, reading: reading, document: document, waiter: waiter)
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
    nonisolated public static func hasPending(_ sessionId: String) -> Bool {
        WaitingArrival.hasBoundary(in: sessionId)
    }
    nonisolated public static func hasPersonWaiting(_ sessionId: String) -> Bool {
        WaitingArrival.blocking(in: sessionId) != nil
    }
    nonisolated static func waitingArrival(_ sessionId: String) -> WaitingArrival? {
        WaitingArrival.blocking(in: sessionId)
    }
    func waitingArrival(in sessionId: String) -> WaitingArrival? {
        waiting(in: sessionId).blocking?.arrivalKind
    }
    func batchArrival(in session: String, for turn: Turn) -> (kind: WaitingArrival, crossed: Bool)? {
        guard let offer = waiting(in: session).blocking else { return nil }
        let operation = offer.turn.rows.viewpoint?.checked(in: session)?.operation
        let crossed = !offer.arrival.cardAnswer && offer.turn.messageAttribution?.speaker == .owner
            && operation?.invocation == turn.outerInvocationID && (operation?.turn == turn.id || operation?.run == turn.run)
        return (offer.arrivalKind, crossed)
    }

    private func waiting(in sessionId: String) -> (boundary: Bool, blocking: Offer?) {
        guard let turn = open[sessionId], let offers = pending[sessionId] else { return (false, nil) }
        var boundary = false
        for offer in offers where turn.takes(offer) {
            if offer.blocksUnstarted { return (true, offer) }
            boundary = true
        }
        return (boundary, nil)
    }
    private func syncPendingFlag(_ sessionId: String) {
        let next = waiting(in: sessionId)
        WaitingArrival.publish(boundary: next.boundary, blocking: next.blocking?.arrivalKind, in: sessionId)
    }
    private var delivering: [String: ScopedWaiter] = [:]
    private var reserved: [String: [Offer]] = [:]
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

    func markReplayedDelivered(_ runs: Set<String>, sessionId: String, checkpoint: TurnCheckpointWriter?) async throws -> Bool {
        guard let turn = open[sessionId] else { return false }
        let delivered = runs.intersection(replayed[sessionId] ?? []).subtracting(withdrawn[turn.token] ?? []).subtracting(stoppedRestorations[sessionId] ?? [])
        defer { releaseDelivery(delivered) }
        let confirmation = try await confirm(delivered, session: sessionId, reader: turn.turn, checkpoint: checkpoint)
        guard open[sessionId]?.token == turn.token else { return false }
        answered.withLock { answers in for run in confirmation.runs { answers[run] = turn.steered(sessionId) } }
        for offer in reserved[sessionId] ?? [] where confirmation.runs.contains(offer.turn.run) { offer.waiter.resume() }
        let settled = runs.subtracting(delivered).union(confirmation.runs)
        replayed[sessionId]?.subtract(settled)
        stoppedRestorations[sessionId]?.subtract(runs)
        if stoppedRestorations[sessionId]?.isEmpty == true { stoppedRestorations[sessionId] = nil }
        reserved[sessionId]?.removeAll { settled.contains($0.turn.run) }
        if reserved[sessionId]?.isEmpty == true { reserved[sessionId] = nil }
        syncPendingFlag(sessionId)
        if let failure = confirmation.failure { throw failure }
        return true
    }
    private struct Listener {
        let token: UUID
        let edge: AsyncStream<Offer>.Continuation
    }
    private var listeners: [String: [UUID: Listener]] = [:]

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

    func offerWork(_ arrival: TurnArrival, turn: Turn, in session: String, waiter: ScopedWaiter) -> Bool {
        let reading = Reading(text: arrival.words, attachments: arrival.attachments, spot: nil)
        let offer = Offer(arrival: arrival, turn: turn, reading: reading, document: nil, waiter: waiter)
        guard let reader = open[session], offer.work?.joining == reader.turnId, reader.takes(offer) else { return false }
        post(offer, sessionId: session)
        return true
    }

    func canHear(_ offer: Offer, sessionId: String, run: String) -> Bool {
        guard offer.work == nil, let turn = open[sessionId], turn.run == run, turn.takes(offer) else { return false }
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
        let persist: Persister?
        let joined: (@Sendable (String) -> Void)?
        let helper: Bool
        let turn: Turn
        var withdrawalWriter: TurnCheckpointWriter?
        var hasJoinedMessage = false
        var unsaved: Set<String> = []

        func steered(_ sessionId: String) -> TurnAdmission.Steered {
            TurnAdmission.Steered(sessionID: sessionId, turnID: turnId, runID: run, requestID: door?.correlationId, context: door?.threadId)
        }

        func takes(_ offer: Offer) -> Bool {
            guard persist != nil, !helper, !unsaved.contains(offer.turn.run) else { return false }
            guard ChatTurnSteering.rootKey(offer.turn.dataRoot) == ChatTurnSteering.rootKey(dataRoot) else { return false }
            let from = offer.turn
            if let reply = offer.work?.reply, reply != (door ?? turn.envelope?.replyRoute) { return false }
            guard from.envelope?.workIdentity != "intent:chat" else { return false }
            guard turn.fileAccessCeiling.holds(from.fileAccessCeiling),
                  from.originPrincipal == turn.originPrincipal || offer.arrival.setGoingBy == turnId else { return false }
            let held = PeerDataTaint.carried(turn: turn), incoming = PeerDataTaint.carried(turn: from)
            return held.elevated.isEmpty && incoming.elevated.isEmpty
                && Set(incoming.sources).isSubset(of: Set(held.sources))
        }
    }

    private var open: [String: OpenTurn] = [:]
    private var lastTurnActivityAt: [String: Date] = [:]
    nonisolated private static let openRoots = Mutex<[String: OpenRoot]>([:])
    nonisolated private static let moveListeners = Mutex<[UUID: MoveListener]>([:])
    private struct OpenRoot: Sendable { let root: String; let helper: Bool; let run: String }
    private struct MoveListener: Sendable { let root: String; let opens: Bool; let edge: AsyncStream<Void>.Continuation }
    private init() {}

    nonisolated static func rootKey(_ dataRoot: URL) -> String {
        dataRoot.standardizedFileURL.resolvingSymlinksInPath().path
    }

    nonisolated public static func turnEnds(dataRoot: URL) -> AsyncStream<Void> { listen(dataRoot, opens: false) }

    nonisolated static func turnMoves(dataRoot: URL) -> AsyncStream<Void> { listen(dataRoot, opens: true) }

    nonisolated private static func listen(_ dataRoot: URL, opens: Bool) -> AsyncStream<Void> {
        let (stream, edge) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        moveListeners.withLock { $0[id] = MoveListener(root: rootKey(dataRoot), opens: opens, edge: edge) }
        edge.onTermination = { _ in ChatTurnSteering.moveListeners.withLock { _ = $0.removeValue(forKey: id) } }
        return stream
    }

    nonisolated private static func turnMoved(_ dataRoot: URL, opened: Bool) {
        let root = rootKey(dataRoot)
        if !opened { Speech.changed(root) }
        for listener in moveListeners.withLock({ Array($0.values) }) where listener.root == root && (listener.opens || !opened) {
            listener.edge.yield()
        }
    }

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
        Self.openRoots.withLock { $0[sessionId] = OpenRoot(root: Self.rootKey(dataRoot), helper: helper, run: turn.run) }
        noteTurnActivity(for: dataRoot, at: Date())
        AgentOpened.shared.began(sessionId)
        syncPendingFlag(sessionId)
        Self.turnMoved(dataRoot, opened: true)
        return token
    }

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
        pending[sessionId]?.removeAll { offer in
            guard offer.work?.joining != nil else { return false }
            offer.waiter.resume()
            return true
        }
        if pending[sessionId]?.isEmpty == true { pending[sessionId] = nil }
        syncPendingFlag(sessionId)
        Self.turnMoved(turn.dataRoot, opened: false)
    }

    func waitForEnd(_ reader: TurnAdmission.Steered) async throws {
        guard let held = open[reader.sessionID], held.turnId == reader.turnID, held.run == reader.runID else { return }
        for await _ in Self.turnEnds(dataRoot: held.dataRoot) {
            if open[reader.sessionID]?.token != held.token { return }
        }
        throw CancellationError()
    }

    public func isTurnOpen(sessionId: String, turnID: String) -> Bool {
        open[sessionId]?.turnId == turnID
    }

    func openTurnID(in sessionId: String) -> String? { open[sessionId]?.turnId }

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

    public func canAttributeToOpeningMessage(sessionId: String, turn: Turn, dataRoot: URL) -> Bool {
        guard let held = open[sessionId], held.turnId == turn.id, held.run == turn.run,
              Self.rootKey(held.dataRoot) == Self.rootKey(dataRoot) else { return false }
        return !held.hasJoinedMessage
    }

    nonisolated static func answering(in session: String, root: String) -> Bool {
        openRoots.withLock { $0[session]?.root == root }
    }

    nonisolated static func openRuns() -> Set<String> {
        openRoots.withLock { Set($0.values.map(\.run)) }
    }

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

    func withdraw(sessionId: String, run: String, waiter: ScopedWaiter? = nil, restored: Bool = false, reader: UUID? = nil) async -> Withdrawal {
        if let delivery = delivering[run] { await settle { await delivery.park() } }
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
        reserved[sessionId, default: []] += taken
        syncPendingFlag(sessionId)
        for offer in taken where !offer.saved {
            if Task.isCancelled || ChatCancelFlag.isRaised(cancelFlagPath) { return [] }
            guard reserved[sessionId]?.contains(where: { $0.turn.run == offer.turn.run }) == true else { continue }
            if let work = offer.work, !(await work.current()) {
                guard open[sessionId]?.token == turn.token else { return [] }
                reserved[sessionId]?.removeAll { $0.turn.run == offer.turn.run }
                if work.joining != nil { offer.waiter.resume() }
                continue
            }
            let committed = await persist(sessionId, offer)
            guard open[sessionId]?.token == turn.token else { return [] }
            guard let index = reserved[sessionId]?.firstIndex(where: { $0.turn.run == offer.turn.run }) else { continue }
            guard committed else {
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

    func markDelivered(_ offers: [Offer], sessionId: String, checkpoint: TurnCheckpointWriter?) async throws -> Bool {
        guard let turn = open[sessionId] else { return false }
        let held = Set((reserved[sessionId] ?? []).map { $0.turn.run })
        let runs = held.intersection(offers.map { $0.turn.run })
        defer { releaseDelivery(runs) }
        let confirmation = try await confirm(runs, session: sessionId, reader: turn.turn, checkpoint: checkpoint)
        guard open[sessionId]?.token == turn.token else { return false }
        for offer in offers where confirmation.runs.contains(offer.turn.run) {
            guard let index = reserved[sessionId]?.firstIndex(where: { $0.turn.run == offer.turn.run }) else { continue }
            if let id = offer.batchID {
                guard confirmation.ids.contains(id) else { throw Unconfirmed(cause: ExperienceStore.LawError.unknown(id)) }
            }
            reserved[sessionId]?.remove(at: index)
            if offer.work?.joining == nil {
                answered.withLock { $0[offer.turn.run] = turn.steered(sessionId) }
            }
            offer.waiter.resume()
        }
        if reserved[sessionId]?.isEmpty == true { reserved[sessionId] = nil }
        syncPendingFlag(sessionId)
        if let failure = confirmation.failure { throw failure }
        return true
    }

    private func releaseDelivery(_ runs: Set<String>) {
        for run in runs { delivering.removeValue(forKey: run)?.resume() }
    }

    private typealias Confirmation = (runs: Set<String>, ids: Set<String>, failure: Unconfirmed?)

    private func confirm(_ runs: Set<String>, session: String, reader: Turn, checkpoint: TurnCheckpointWriter?) async throws -> Confirmation {
        guard !runs.isEmpty else { return ([], [], nil) }
        guard let checkpoint else { throw Unconfirmed(cause: CocoaError(.fileNoSuchFile)) }
        for run in runs { delivering[run] = ScopedWaiter() }
        do {
            return try await settle { () async throws -> Confirmation in
                let held = await checkpoint.record
                guard held.sessionId == session, held.turnId == reader.id, held.runId == reader.run else {
                    throw ExperienceStore.LawError.reused(held.runId)
                }
                if session == Attention.stream {
                    try await MindStream.claimSteeredArrivals(in: held, reader: reader, runs: runs, writer: checkpoint)
                }
                let (ids, saved) = try await checkpoint.confirmDelivery(runs)
                if !ids.isEmpty {
                    do { try await MindStream.finishConfirmedArrivals(ids, in: saved, reader: reader) }
                    catch { return (saved.pendingMessageRuns ?? [], [], Unconfirmed(cause: error)) }
                }
                if saved.pendingMessageRuns != nil {
                    do {
                        try await MessageDelivery.finish(saved, root: reader.dataRoot)
                        await checkpoint.messagesBound()
                    } catch { return (runs, ids, Unconfirmed(cause: error)) }
                }
                return (runs, ids, nil)
            }
        } catch { throw Unconfirmed(cause: error) }
    }

    nonisolated static func deliveryText(_ text: String, words: String, turn: Turn, crossing: String?) -> String {
        let who: String
        switch turn.originPrincipal {
        case "person": who = "The user"
        case "self": who = "You"
        case "agent:unknown": who = "An agent"
        default: who = turn.origin?.agent ?? turn.envelope?.agent ?? "An agent"
        }
        let door = turn.arrivalSurface(authorizing: turn.envelope?.surface ?? "chat")
        guard turn.originPrincipal != "person", turn.originPrincipal != "self" else {
            let above = HeardTo.toldAbove(turn.rows.inHand, turn.rows.heardTo, revision: turn.rows.draftRevision?.comparison(edit: words))
            let sent = crossing == nil ? "just sent" : "sent"
            return "[\(who) \(sent) this from \(door)]\n"
                + (above.map { $0 + "\n" } ?? "") + (turn.saidBeside + [crossing].compactMap { $0 }).map { "[\($0)]\n" }.joined() + text
        }
        return "[\(who) sent this just now from \(door), while you were working. Everything between the marks is theirs]:\n"
            + EvidenceFrame.quoted(text)
    }
}
