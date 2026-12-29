import SenseCore
import DeskCore
import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `AdaptiveMemoryPromoter.swift` | Admit owed turns, checking conversation kind only when it can change their share |

public actor AdaptiveMemoryPromoter {
    public static let shared = AdaptiveMemoryPromoter()

    var memory: MemoryStore?
    var memoryManager: (any MemoryManaging)?
    var personName: (@Sendable () throws -> String?)? = nil
    var reconcilePromiseCard: (@Sendable (MyQueue.Entry, DeskStore) async throws -> Void)?
    var finishInterpretation: (@Sendable (AfterTurnContext, String, [AfterTurnPart]) async -> Bool)?
    var door: LivedMomentDoor?
    var inFlightMoments: Set<String> = []
    private var awaitingJudgment: [String: [@Sendable () async -> Void]] = [:]
    private var owedRecordings: [UUID: Task<String?, Never>] = [:]
    var recoveries: [String: (value: RecoveryCheckpoint, route: String?)] = [:]
    var pendingLiveObservations = 0
    var observationTail: Task<AdaptiveMemoryObservation, Never>?
    var liveOperations: [UUID: Task<AdaptiveMemoryObservation, Never>] = [:]
    var observationID: UUID?
    var stopped = false
    var owedDrain: Task<AdaptiveMemoryObservation, Never>?
    var owedDrainAsked = false
    var heldDrainIsIdle: (@Sendable () async -> Bool)?
    var adaptivePromotionEnabled: (@Sendable () throws -> Bool)?

    public init(
        memory: MemoryStore? = nil,
        memoryManager: (any MemoryManaging)? = nil,
        adaptivePromotionEnabled: (@Sendable () throws -> Bool)? = nil
    ) {
        self.memory = memory
        self.memoryManager = memoryManager
        self.adaptivePromotionEnabled = adaptivePromotionEnabled
    }

    public func configure(
        memory: MemoryStore?,
        memoryManager: (any MemoryManaging)? = nil,
        adaptivePromotionEnabled: (@Sendable () throws -> Bool)? = nil,
        personName: (@Sendable () throws -> String?)? = nil,
        reconcilePromiseCard: (@Sendable (MyQueue.Entry, DeskStore) async throws -> Void)? = nil
    ) {
        guard !stopped else { return }
        self.memory = memory
        if let memoryManager { self.memoryManager = memoryManager }
        if let personName { self.personName = personName }
        if let reconcilePromiseCard { self.reconcilePromiseCard = reconcilePromiseCard }
        if let adaptivePromotionEnabled {
            self.adaptivePromotionEnabled = adaptivePromotionEnabled
        }
    }

    public func observeTurnWithReport(
        userMessage: String,
        assistantMessage: String,
        sessionId: String,
        surface: String = "chat",
        moment: String?,
        turn: Turn,
        senseReads: SenseTurnReads?
    ) async -> AdaptiveMemoryObservation {
        guard !stopped else {
            return AdaptiveMemoryObservation(proposals: [], extraction: .init(candidates: [], semanticStatus: .skipped))
        }
        let origin = turn.afterTurnOrigin
        let previous = observationTail
        let id = UUID()
        observationID = id
        pendingLiveObservations += 1
        let operation = Task {
            defer {
                self.pendingLiveObservations -= 1
                self.liveOperations[id] = nil
                if observationID == id { observationTail = nil; observationID = nil }
            }
            _ = await previous?.value
            let observation = await self.interpretAndObserve(userMessage: userMessage,
                assistantMessage: assistantMessage,
                sessionId: sessionId, surface: surface, origin: origin,
                moment: moment, turn: turn, senseReads: senseReads)
            if let moment, observation.extraction.semanticStatus != .deferred { self.judged(moment) }
            return observation
        }
        observationTail = operation
        liveOperations[id] = operation
        let observation = await withTaskCancellationHandler {
            await operation.value
        } onCancel: {
            operation.cancel()
        }
        if !stopped, let heldDrainIsIdle { await drainHeldAtIdle(isIdle: heldDrainIsIdle) }
        return observation
    }

    @discardableResult
    public func recordOwedTurn(
        userMessage: String,
        assistantMessage: String,
        sessionId: String,
        surface: String = "chat",
        standingAgentName: String? = nil,
        repliedAt: Date? = nil,
        recalled: ShownRecall? = nil,
        heardWaits: [String]? = nil,
        turn: Turn
    ) async -> String? {
        guard let door else { return nil }
        let origin = turn.afterTurnOrigin
        let steer = PeerDataTaint.carried(turn: turn, surface: surface)
        var momentTurn = CognitiveMomentTurn(
            sessionId: sessionId, surface: surface, user: userMessage,
            asked: origin?.userMessage ?? userMessage, assistant: assistantMessage,
            turnId: turn.id, runId: turn.run, messageId: origin?.messageId,
            occurredAt: origin?.occurredAt, repliedAt: repliedAt, took: origin?.took, standingAgentName: standingAgentName,
            envelope: TurnEnvelope.current(turn: turn, surface: surface).persistedMetadata(),
            elevatedSources: steer.elevated, originPrincipal: turn.originPrincipal,
            attribution: origin.map(\.attribution) ?? turn.messageAttribution,
            carriedSources: steer.sources, careWakes: origin?.careWakes, fileAccessCeiling: turn.fileAccessCeiling)
        momentTurn.heardWaits = heardWaits
        momentTurn.recalled = recalled
        momentTurn.ownWork = turn.ownWork
        let owedTurn = momentTurn
        let recordingID = UUID()
        let recording = Task<String?, Never> {
            defer { owedRecordings[recordingID] = nil }
            let careWake = owedTurn.isCareWake
            let ownWork: Bool
            if !careWake, owedTurn.messageId?.isEmpty == false, !Self.personSpoke(owedTurn) {
                ownWork = await conversationKind(sessionId)?.isOwnWork == true
            } else {
                ownWork = false
            }
            let whole = Self.wholeMoment(careWake: careWake, ownWork: ownWork, messageID: owedTurn.messageId)
            guard let share = await self.share(whole: whole,
                                               settles: { await self.actedWhileOpen(owedTurn, dataRoot: door.dataRoot) != false }) else { return nil }
            var recorded = owedTurn
            if share == .settlement { recorded.settlesOnly = true }
            let kept = recorded
            let id = await settle { await door.recordOwed(kept) }
            if let id, !stopped { inFlightMoments.insert(id) }
            return id
        }
        owedRecordings[recordingID] = recording
        return await recording.value
    }

    public func whenJudged(_ moment: String, _ done: @escaping @Sendable () async -> Void) {
        awaitingJudgment[moment, default: []].append(done)
        if stopped { judged(moment) }
    }

    func judged(_ moment: String) {
        for done in awaitingJudgment.removeValue(forKey: moment) ?? [] { Task { await done() } }
    }

    func judgedAll() {
        for moment in Array(awaitingJudgment.keys) where stopped || !inFlightMoments.contains(moment) { judged(moment) }
    }

    public func sleep() async {
        stopped = true
        for operation in liveOperations.values { operation.cancel() }
        await shutdown()
    }

    public func shutdown() async {
        stopped = true
        heldDrainIsIdle = nil
        let recordings = Array(owedRecordings.values)
        for recording in recordings { _ = await recording.value }
        _ = await observationTail?.value
        judgedAll()
    }

    public func configureInterpretation(
        isIdle: @escaping @Sendable () async -> Bool,
        finish: @escaping @Sendable (AfterTurnContext, String, [AfterTurnPart]) async -> Bool,
        door: LivedMomentDoor? = nil
    ) {
        self.door = door
        heldDrainIsIdle = isIdle
        finishInterpretation = finish
        Fault.moved(.mind)
    }

    func conversationKind(_ sessionID: String) async -> ChatThreadKind? {
        guard let memory, let root = await memory.owningDataRoot() else { return nil }
        return SessionConversation.kind(sessionID, dataRoot: root, includingArchived: true)
    }

    private func interpretAndObserve(userMessage: String, assistantMessage: String,
                                     sessionId: String,
                                     surface: String, origin: AfterTurnOrigin?,
                                     moment: String?, turn: Turn,
                                     senseReads: SenseTurnReads?) async -> AdaptiveMemoryObservation {
        let skipped = AdaptiveMemoryObservation(proposals: [], extraction: .init(
            candidates: [], semanticStatus: .skipped
        ))
        defer { if let moment { inFlightMoments.remove(moment) } }
        guard door != nil, let moment, inFlightMoments.contains(moment),
              !Task.isCancelled, let memory else { return skipped }
        return await interpretMemoryManager(
            memory: memory, userMessage: userMessage,
            assistantMessage: assistantMessage, sessionId: sessionId, surface: surface,
            origin: origin, turnId: turn.id,
            momentID: moment, turn: turn, senseReads: senseReads)
    }

    enum MomentShare: Sendable { case whole, settlement }

    func share(whole: Bool, settles: () async -> Bool) async -> MomentShare? {
        guard !whole else { return .whole }
        return await settles() ? .settlement : nil
    }

    func actedWhileOpen(_ turn: CognitiveMomentTurn, dataRoot: URL) async -> Bool? {
        do {
            if let id = turn.turnId { try await (TurnTraceContext.bus ?? .shared).flush(turnId: id) }
            let acts = try await MemoryManagerAct.completedActs(turn, dataRoot: dataRoot)
            guard !acts.isEmpty else { return false }
            return try await DeskStore(dataRoot: dataRoot).liveState().items.contains { MemoryManagerAct.canSettle($0, with: acts) }
        } catch {
            TurnTraceBus.fire(TurnTraceEvent(turnId: turn.turnId ?? turn.sessionId, kind: "memory.promise.evidence",
                sessionId: turn.sessionId, surface: turn.surface,
                payload: .object(["unavailable": .string(error.localizedDescription)]), turn: nil))
            return nil
        }
    }

    static func settlementWords(_ turn: CognitiveMomentTurn) -> String {
        personSpoke(turn) ? turn.asked : ""
    }

    package static func personSpoke(_ turn: CognitiveMomentTurn) -> Bool {
        if let attribution = turn.attribution { return attribution.speaker == .owner }
        return personSpoke(principal: turn.originPrincipal, standingAgent: turn.standingAgentName,
            envelope: TurnEnvelope.fromPersistedMetadata(turn.envelope), surface: turn.surface)
    }

    func replyDelivered(_ turn: CognitiveMomentTurn) async -> Bool {
        guard turn.repliedAt != nil, !turn.assistant.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              turn.standingAgentName == nil, turn.originPrincipal == "person" || turn.originPrincipal == "self",
              let envelope = TurnEnvelope.fromPersistedMetadata(turn.envelope),
              AgentBridgeCompletionRoute.Kind(surface: envelope.replyRoute.surface) == .local,
              let kind = await conversationKind(turn.sessionId) else { return false }
        return kind == .direct || kind == .channel || Self.personSpoke(turn)
    }

    private static func wholeMoment(careWake: Bool, ownWork: Bool, messageID: String?) -> Bool {
        careWake || (!ownWork && messageID?.isEmpty == false)
    }

    static func personSpoke(principal: String?, standingAgent: String?, envelope: @autoclosure () -> TurnEnvelope?, surface: String) -> Bool {
        principal == "person" && standingAgent == nil && envelope().map { $0.agent == nil && $0.otherSender == nil } == true
            && MemoryDataProvenance.author(surface: surface, peer: false) == "user"
    }

    static func otherSpeaker(_ attribution: MessageAttribution?, standing: String?, envelope: TurnEnvelope?,
                             surface: String, words: String, attested: Bool) -> String? {
        if let attribution { return attribution.speaker == .owner ? nil : attribution.speakerKey }
        if let standing { return standing }
        guard !attested else { return nil }
        if let sender = envelope?.otherSender { return sender }
        guard PeerTurnEffectPolicy.isPeerBridge(surface: surface) || PeerTurnEffectPolicy.isPeerBridge(surface: envelope?.surface ?? "")
            || envelope?.agent == "peer" else { return nil }
        return bridgeSender(words)
    }

    static func reflectionClass(surface: String, session: String?, principal: String?, whole: Bool, peer: Bool, reply: String) -> String {
        let author = MemoryDataProvenance.author(surface: surface, peer: peer || principal?.hasPrefix("agent:") == true)
        let speaker: String
        if author == "app" { speaker = "app" }
        else if session == Happening.stream || principal == "self" || !whole { speaker = "self" }
        else { speaker = author == "peer" ? "peer" : "person" }
        let size = reply.trimmingCharacters(in: .whitespacesAndNewlines).count
        let key = speaker + ":" + (size == 0 ? "none" : size < 100 ? "short" : "long")
        return whole ? key : "settles:" + key
    }

    package enum ExperienceOutcome: String, Sendable {
        case empty, yielded

        package func encoded() throws -> Data {
            try JSONValue.object(["outcome": .string(rawValue)]).serializedData(pretty: false)
        }

        static func decode(_ data: Data) throws -> Self {
            guard case .string(let value) = try JSONValue.parse(data).objectValue?["outcome"],
                  let outcome = Self(rawValue: value) else { throw CocoaError(.fileReadCorruptFile) }
            return outcome
        }
    }

    @concurrent package static func emptyRoundReading(dataRoot: URL, kind: String, subject: String, cMiss: Double, maySkip: Bool) async throws -> JSONValue {
        let rows = try await ExperienceStore.at(dataRoot).details(.init(sources: ["mind"], subjects: [subject], kinds: [kind],
            from: Date().addingTimeInterval(-Attention.horizon), limit: Attention.thoughtRecordLimit, newestFirst: true))
        var empty = 0
        for row in rows {
            if try ExperienceOutcome.decode(row.row) == .empty { empty += 1 }
        }
        let standing = Expectation.stands(hits: empty, tries: rows.count, cHit: 1, cMiss: cMiss)
        let quiet = maySkip && standing.stands && Double.random(in: 0..<1) >= Expectation.withholding(tries: rows.count, hits: empty)
        return .object(["class": .string(subject), "tries": .int(Int64(rows.count)), "empty": .int(Int64(empty)),
                        "lower": .double(standing.lower), "stands": .bool(standing.stands), "quiet": .bool(quiet)])
    }

    package func reflectionReading(user: String, reply: String, session: String?, surface: String, standingAgent: String?, turn: Turn,
                                   routine: Bool, holdsPromises: Bool) async -> JSONValue? {
        guard let door else { return nil }
        do {
            let kind = try SessionConversation.checkedKind(session, dataRoot: door.dataRoot, includingArchived: true)
            let mind = session == Happening.stream
            let attribution = turn.afterTurnOrigin?.attribution ?? turn.messageAttribution
            let personSpoke = attribution.map { $0.speaker == .owner } ?? Self.personSpoke(principal: turn.originPrincipal, standingAgent: standingAgent, envelope: turn.envelope, surface: surface)
            let whole = Self.wholeMoment(careWake: mind && !turn.careWakes.isEmpty && !reply.isEmpty,
                                         ownWork: kind?.isOwnWork == true && !personSpoke, messageID: turn.afterTurnOrigin?.messageId)
            let peer = Self.otherSpeaker(attribution, standing: standingAgent, envelope: turn.envelope, surface: surface,
                                         words: user, attested: false) != nil
            let subject = Self.reflectionClass(surface: surface, session: session, principal: turn.originPrincipal, whole: whole, peer: peer, reply: reply)
            let reading = try await Self.emptyRoundReading(dataRoot: door.dataRoot, kind: "reflection", subject: subject,
                cMiss: 4, maySkip: !holdsPromises && kind != nil && (!whole || (routine && subject.hasPrefix("self:"))))
            guard !whole, case .object(var fields) = reading, fields["quiet"] == .bool(true) else { return reading }
            let evidence = CognitiveMomentTurn(sessionId: session ?? "", surface: surface, user: "", asked: "", assistant: "", turnId: turn.id)
            if await actedWhileOpen(evidence, dataRoot: door.dataRoot) != true { fields["quiet"] = .bool(false) }
            return .object(fields)
        } catch {
            nativeLog("MemoryV2: reflection record unavailable: %@", error.localizedDescription)
            return nil
        }
    }

    func unavailablePromotionPolicy(_ error: Error, surface: String, momentID: String, basis: OwedBasis?) async -> AdaptiveMemoryObservation {
        let cause = error.localizedDescription
        if !Self.isCancellation(error) { await waitForChange(momentID, since: basis, cause: .trust, words: cause) }
        nativeLog("memory: whether I may keep new facts could not be read: %@", cause)
        return AdaptiveMemoryObservation(proposals: [], extraction: .init(candidates: [], semanticStatus: .failed,
            failure: AfterTurnMemoryFailure(reason: .trustUnavailable, recovery: cause, model: nil, surface: surface)))
    }

    func promotionPolicyEnabled() async throws -> Bool {
        guard let adaptivePromotionEnabled else { return true }
        return try adaptivePromotionEnabled()
    }

    static let momentOperationKey = "moment_op"

    public static func encodedMeaning(_ interpretation: AfterTurnInterpretation) -> JSONValue? {
        guard let data = try? JSONEncoder().encode(interpretation) else { return nil }
        return try? JSONValue.parse(data)
    }

    public static func decodedMeaning(_ value: JSONValue) -> AfterTurnInterpretation? {
        guard let data = try? value.serializedData(pretty: false) else { return nil }
        return try? JSONDecoder().decode(AfterTurnInterpretation.self, from: data)
    }

    static func whyInterpretation(turn: String, session: String, surface: String,
                                  route: TurnEnvelope.DeliveryRoute?, outcome: String, heldTurn: Turn?, careFaults: [String]? = nil,
                                  decided: AfterTurnInterpretation? = nil, owedParts: [AfterTurnPart: String] = [:], recalled: RecalledUse? = nil) {
        var fields: [String: JSONValue] = ["lane": .string("interpretation"), "outcome": .string(outcome)]
        if let decided {
            fields["decided"] = .object(["memories": .int(Int64(decided.memories?.count ?? 0)), "cares": .int(Int64(decided.cares?.count ?? 0)),
                "promises": .int(Int64(decided.promises?.count ?? 0)), "settled": .int(Int64(decided.settled?.count ?? 0))])
        }
        if let careFaults, !careFaults.isEmpty { fields["careFaults"] = .array(careFaults.map(JSONValue.string)) }
        if !owedParts.isEmpty {
            fields["owedParts"] = .object(Dictionary(uniqueKeysWithValues: owedParts.map { ($0.key.rawValue, .string($0.value)) }))
        }
        if let recalled {
            func sources(_ memories: [RecalledMemory]) -> JSONValue {
                .array(memories.map { .object(["atom": .string(String($0.id.rawValue.prefix(16))), "source": .string($0.source)]) })
            }
            fields["leaned"] = sources(recalled.leaned)
            fields["unused"] = sources(recalled.unused)
            fields["lateUse"] = .int(Int64(recalled.leaned.filter { $0.opened == true }.count))
        }
        TurnTraceBus.fire(TurnTraceEvent(turnId: turn, kind: "mind.why", sessionId: session, surface: surface,
            destinationId: route?.destinationId, threadId: route?.threadId, payload: .object(fields), turn: heldTurn))
    }
}
