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
    var recordedMoments: [String: String] = [:]
    private var owedRecordings: [UUID: Task<String?, Never>] = [:]
    var recoveries: [String: RecoveryCheckpoint] = [:]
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
            return await self.interpretAndObserve(userMessage: userMessage,
                assistantMessage: assistantMessage,
                sessionId: sessionId, surface: surface, origin: origin,
                turnId: turn.id, turn: turn, senseReads: senseReads)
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
        turn: Turn
    ) async -> String? {
        guard let door else { return nil }
        let origin = turn.afterTurnOrigin
        let steer = PeerDataTaint.carried(turn: turn, surface: surface)
        let momentTurn = CognitiveMomentTurn(
            sessionId: sessionId, surface: surface, user: userMessage,
            asked: origin?.userMessage ?? userMessage, assistant: assistantMessage,
            turnId: turn.id, runId: turn.run, messageId: origin?.messageId,
            occurredAt: origin?.occurredAt, repliedAt: repliedAt, took: origin?.took, standingAgentName: standingAgentName,
            envelope: TurnEnvelope.current(turn: turn, surface: surface).persistedMetadata(),
            elevatedSources: steer.elevated, originPrincipal: turn.originPrincipal,
            userSpeakerAttested: Self.attestedUserSpeaker(turn, standingAgent: standingAgentName, surface: surface) ? true : nil,
            attribution: origin?.attribution ?? turn.messageAttribution,
            carriedSources: steer.sources, careWakes: origin?.careWakes, fileAccessCeiling: turn.fileAccessCeiling)
        let attestedPerson = momentTurn.userSpeakerAttested == true && turn.envelope?.surface.trimmedNonEmpty != nil
        let recordingID = UUID()
        let turnID = turn.id
        let recording = Task<String?, Never> {
            defer { owedRecordings[recordingID] = nil }
            let careWake = momentTurn.isCareWake
            let ownWork: Bool
            if !careWake, momentTurn.messageId?.isEmpty == false, !attestedPerson, !Self.personSpoke(momentTurn) {
                ownWork = await conversationKind(sessionId)?.isOwnWork == true
            } else {
                ownWork = false
            }
            let whole = Self.wholeMoment(careWake: careWake, ownWork: ownWork, messageID: momentTurn.messageId)
            guard let share = await self.share(whole: whole,
                                               settles: { await self.actedWhileOpen(momentTurn, dataRoot: door.dataRoot) != false }) else { return nil }
            var recorded = momentTurn
            if share == .settlement { recorded.settlesOnly = true }
            let kept = recorded
            let id = await settle { await door.recordOwed(kept) }
            if let id, !stopped {
                inFlightMoments.insert(id)
                recordedMoments[turnID] = id
            }
            return id
        }
        owedRecordings[recordingID] = recording
        return await recording.value
    }

    private func liveMomentID(turnId: String) -> String? {
        guard door != nil, let id = recordedMoments[turnId] else { return nil }
        return inFlightMoments.contains(id) ? id : nil
    }

    public func sleep() async {
        stopped = true
        heldDrainIsIdle = nil
        for operation in liveOperations.values { operation.cancel() }
        let recordings = Array(owedRecordings.values)
        for recording in recordings { _ = await recording.value }
        _ = await observationTail?.value
    }

    public func shutdown() async {
        stopped = true
        heldDrainIsIdle = nil
        let recordings = Array(owedRecordings.values)
        for recording in recordings { _ = await recording.value }
        _ = await observationTail?.value
    }

    public func configureInterpretation(
        isIdle: @escaping @Sendable () async -> Bool,
        finish: @escaping @Sendable (AfterTurnContext, String, [AfterTurnPart]) async -> Bool,
        door: LivedMomentDoor? = nil
    ) {
        self.door = door
        heldDrainIsIdle = isIdle
        finishInterpretation = finish
    }

    public func relevantRecallIDs(query: String, candidates: [MemoryManagerExistingMemory], generation: String? = nil,
        topK: Int? = nil, turn: Turn? = nil) async throws -> Set<String> {
        guard let memoryManager else {
            throw MemoryV2Error.underlying("Recall relevance is unavailable. Configure the selected memory model in Settings, then retry this query.")
        }
        switch await memoryManager.relevantRecallIDs(query: query, candidates: candidates, generation: generation, topK: topK, turn: turn) {
        case .success(let ids): return ids
        case .failure(let failure):
            throw MemoryV2Error.underlying("""
                Recall relevance could not be checked (\(failure.reason.rawValue)). \(failure.recovery) Nothing was returned as a memory answer.
                """)
        }
    }

    func conversationKind(_ sessionID: String) async -> ChatThreadKind? {
        guard let memory, let root = await memory.owningDataRoot() else { return nil }
        return SessionConversation.kind(sessionID, dataRoot: root, includingArchived: true)
    }

    private func interpretAndObserve(userMessage: String, assistantMessage: String,
                                     sessionId: String,
                                     surface: String, origin: AfterTurnOrigin?,
                                     turnId: String?, turn: Turn,
                                     senseReads: SenseTurnReads?) async -> AdaptiveMemoryObservation {
        let skipped = AdaptiveMemoryObservation(proposals: [], extraction: .init(
            candidates: [], semanticStatus: .skipped
        ))
        let momentID = turnId.flatMap { liveMomentID(turnId: $0) }
        defer {
            if let momentID { inFlightMoments.remove(momentID) }
            if let turnId { recordedMoments[turnId] = nil }
        }
        guard let momentID,
              !Task.isCancelled, let memory else { return skipped }
        return await interpretMemoryManager(
            memory: memory, userMessage: userMessage,
            assistantMessage: assistantMessage, sessionId: sessionId, surface: surface,
            origin: origin, turnId: turnId,
            momentID: momentID, turn: turn, senseReads: senseReads)
    }

    private static func wholeMoment(careWake: Bool, ownWork: Bool, messageID: String?) -> Bool {
        careWake || (!ownWork && messageID?.isEmpty == false)
    }

    static func personSpoke(principal: String?, standingAgent: String?, envelope: @autoclosure () -> TurnEnvelope?, surface: String) -> Bool {
        principal == "person" && standingAgent == nil && envelope().map { $0.agent == nil && $0.otherSender == nil } == true
            && MemoryDataProvenance.author(surface: surface, peer: false) == "user"
    }

    private static func attestedUserSpeaker(_ turn: Turn, standingAgent: String?, surface: String) -> Bool {
        guard let envelope = turn.envelope,
              personSpoke(principal: turn.originPrincipal, standingAgent: standingAgent, envelope: envelope, surface: surface) else { return false }
        let source = ConversationSurfaceProfile(envelope.surface)
        let destination = ConversationSurfaceProfile(surface)
        if source.isIOSRemote && destination.isIOSRemote { return envelope.commandSignatureVerified == true }
        return !source.isRemote && !destination.isRemote && envelope.declaredRemote == false
            && envelope.workIdentity?.hasPrefix("mac_ui:") == true
    }

    static func peerSpeaker(_ standingAgent: String?, _ words: String, envelope: TurnEnvelope?, userAttested: Bool) -> String? {
        if standingAgent == nil && userAttested { return nil }
        return standingAgent ?? envelope?.otherSender ?? bridgeSender(words)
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
                                   routine: Bool) async -> JSONValue? {
        guard let door else { return nil }
        do {
            let kind = try SessionConversation.checkedKind(session, dataRoot: door.dataRoot, includingArchived: true)
            let mind = session == Happening.stream
            let personSpoke = Self.personSpoke(principal: turn.originPrincipal, standingAgent: standingAgent, envelope: turn.envelope, surface: surface)
            let whole = Self.wholeMoment(careWake: mind && !turn.careWakes.isEmpty && !reply.isEmpty,
                                         ownWork: kind?.isOwnWork == true && !personSpoke, messageID: turn.afterTurnOrigin?.messageId)
            let peer = Self.peerSpeaker(standingAgent, user, envelope: turn.envelope,
                userAttested: Self.attestedUserSpeaker(turn, standingAgent: standingAgent, surface: surface)) != nil
            let subject = Self.reflectionClass(surface: surface, session: session, principal: turn.originPrincipal, whole: whole, peer: peer, reply: reply)
            let reading = try await Self.emptyRoundReading(dataRoot: door.dataRoot, kind: "reflection", subject: subject,
                cMiss: 4, maySkip: kind != nil && (!whole || (routine && subject.hasPrefix("self:"))))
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
        await RepairOwed.owe(door?.dataRoot ?? PersistenceCore.defaultDataRoot(),
            id: "trust-policy:adaptive-promotion", kind: .run,
            operation: "memory.promotion.authority", owner: "Trust policy", words: cause,
            nextCall: ToolFailureError.call("app", ["action": .string("doctor.run")])).value
        return AdaptiveMemoryObservation(proposals: [], extraction: .init(candidates: [], semanticStatus: .failed,
            failure: AfterTurnMemoryFailure(reason: .trustUnavailable, recovery: cause, model: nil, surface: surface)))
    }

    func promotionPolicyEnabled() async throws -> Bool {
        guard let adaptivePromotionEnabled else { return true }
        let enabled = try adaptivePromotionEnabled()
        let root = door?.dataRoot ?? PersistenceCore.defaultDataRoot()
        await RepairOwed.settle(root, operation: "memory.promotion.authority",
            evidence: .init(source: "trust", id: TrustCenter.policyURL(dataRoot: root).path)).value
        return enabled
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
                                  meaning: JSONValue? = nil, owedParts: [AfterTurnPart] = []) {
        var fields: [String: JSONValue] = ["lane": .string("interpretation"), "outcome": .string(outcome)]
        if let decided = meaning.flatMap(decodedMeaning) {
            fields["decided"] = .object(["memories": .int(Int64(decided.memories?.count ?? 0)), "cares": .int(Int64(decided.cares?.count ?? 0)),
                "promises": .int(Int64(decided.promises?.count ?? 0)), "settled": .int(Int64(decided.settled?.count ?? 0))])
        }
        if let careFaults, !careFaults.isEmpty { fields["careFaults"] = .array(careFaults.map(JSONValue.string)) }
        if !owedParts.isEmpty { fields["owedParts"] = .array(owedParts.map { .string($0.rawValue) }) }
        TurnTraceBus.fire(TurnTraceEvent(turnId: turn, kind: "mind.why", sessionId: session, surface: surface,
            destinationId: route?.destinationId, threadId: route?.threadId, payload: .object(fields), turn: heldTurn))
    }
}
