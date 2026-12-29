import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import SenseCore
import NativeAgentShared
// Blueprint: | `AdaptiveMemoryPromoter+Recovery.swift` | `AdaptiveMemoryPromoter`: event-owned owed-turn recovery with recorded provenance |

extension AdaptiveMemoryPromoter {
    static func isCancellation(_ error: Error) -> Bool {
        Task.isCancelled || error is CancellationError
            || (error as? AfterTurnInterpretationFailure) == .cancellation
            || (error as? AfterTurnMemoryFailure)?.reason == .cancelled
            || (error as? ToolFailureError)?.status == .cancelled
    }

    enum OwedCause: String, Codable, Sendable { case provider, judgment, desk, record, memory, profile, embedding, trust }

    struct OwedBasis: Codable, Equatable, Sendable {
        var route: String? = nil
        var answered: String? = nil
        var build: String? = nil
        var desk: String? = nil
        var record: String? = nil
        var memory: String? = nil
        var profile: String? = nil
        var embedding: String? = nil
        var trust: String? = nil
    }

    struct OwedDependence: Codable, Sendable {
        let cause: OwedCause
        let words: String
        let basis: OwedBasis

        func changed(to now: OwedBasis) -> Bool {
            switch cause {
            case .provider:
                return (now.route != nil && now.route != basis.route) || (now.answered != nil && now.answered != basis.answered)
            case .judgment:
                return (now.route != nil && now.route != basis.route) || (now.build != nil && now.build != basis.build)
            case .desk: return now.desk != basis.desk
            case .record: return now.record != basis.record
            case .memory: return now.memory != basis.memory
            case .profile: return now.profile != basis.profile
            case .embedding: return now.embedding != nil && now.embedding != basis.embedding
            case .trust: return now.trust != nil && now.trust != basis.trust
            }
        }
    }

    struct RecoveryCheckpoint: Codable, Sendable {
        var wait: OwedDependence?
        var captures: [MemoryManagerPromiseCapture]?
        var identities: [String]?
        var judgment: AfterTurnInterpretation?
        var retryPromiseIDs: Set<String>?
        var matchingRejection: String?

        var priorMatchingRejection: String? {
            guard let wait, wait.cause == .provider,
                  AfterTurnMemoryFailure.Reason.judgmentRejections.contains(where: {
                      wait.words.hasPrefix("After-turn memory failed: " + $0.rawValue + ". ")
                  }) else { return nil }
            return String(wait.words.prefix(480))
        }
    }

    func checkpoint(_ moment: CognitiveLivedMoment) -> RecoveryCheckpoint {
        if let kept = recoveries[moment.id] { return kept.value }
        guard let value = moment.recovery else { return RecoveryCheckpoint() }
        do { return try JSONDecoder().decode(RecoveryCheckpoint.self, from: JSONEncoder().encode(value)) }
        catch {
            nativeLog("memory: moment %@ is judged from the start, its saved progress does not read: %@", moment.id, error.localizedDescription)
            return RecoveryCheckpoint()
        }
    }

    func keepCheckpoint(_ id: String, _ value: RecoveryCheckpoint, door: LivedMomentDoor, answered route: String? = nil) async throws {
        recoveries[id] = (value, route)
        Fault.moved(.mind)
        let json = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(value))
        try await door.saveRecovery(id, json, route)
        recoveries[id] = nil
    }

    func judgmentRoute() async throws -> (admission: ModelAdmission, key: String) {
        guard let memoryManager else {
            throw AfterTurnMemoryFailure(reason: .provider, recovery: "The memory judgment owner is unavailable.", model: nil, surface: "memory")
        }
        let admission = try await memoryManager.judgmentAdmission()
        return (admission, MemoryManagerLane.fingerprint(["memory", admission.provider, admission.model,
            admission.reasoningEffort ?? "", admission.serviceTier ?? ""]))
    }

    func owedBasis(_ moment: CognitiveLivedMoment, cause: OwedCause, door: LivedMomentDoor,
                   route admitted: String?? = nil) async throws -> OwedBasis {
        func signature(_ paths: [URL], accessOnly: Bool = false) throws -> String {
            try paths.map { path -> String in
                do {
                    let attrs = try FileManager.default.attributesOfItem(atPath: path.path)
                    let keys: [FileAttributeKey] = accessOnly
                        ? [.systemFileNumber, .posixPermissions, .ownerAccountID, .groupOwnerAccountID]
                        : [.systemFileNumber, .size, .modificationDate, .posixPermissions, .ownerAccountID, .groupOwnerAccountID]
                    return keys
                        .map {
                            if let date = attrs[$0] as? Date { return String(date.timeIntervalSince1970) }
                            return String(describing: attrs[$0])
                        }.joined(separator: ":")
                } catch CocoaError.fileReadNoSuchFile { return "missing:" + path.lastPathComponent }
            }.joined(separator: "|")
        }
        var basis = OwedBasis()
        switch cause {
        case .provider:
            if let admitted { basis.route = admitted } else { basis.route = (try? await judgmentRoute())?.key }
            if let route = basis.route { basis.answered = try await door.routeAnswer(route) }
        case .judgment:
            if let admitted { basis.route = admitted } else { basis.route = (try? await judgmentRoute())?.key }
            let identity = NativeAgentBuildIdentity.current
            let selected = try AbilityStore(dataRoot: door.dataRoot).selectedPart(AbilityStore.turnDigestID)?.row
            basis.build = MemoryManagerLane.fingerprint([identity.version, identity.build, identity.sourceContentID ?? "",
                selected?["codeFingerprint"]?.stringValue ?? "", selected?["status"]?.stringValue ?? ""])
        case .desk:
            let store = DeskStore(dataRoot: door.dataRoot)
            basis.desk = try signature([store.opsPath, store.basePath, store.archivePath])
        case .memory:
            basis.memory = try signature([door.dataRoot.appendingPathComponent("memory")], accessOnly: true)
                + "|" + signature(["memory/memory.sqlite", "memory/memory.sqlite-wal"].map {
                    door.dataRoot.appendingPathComponent($0)
                })
        case .profile:
            basis.profile = try signature([door.dataRoot.appendingPathComponent("memory")], accessOnly: true)
                + "|" + signature([door.dataRoot.appendingPathComponent("memory/profile.json")])
        case .trust:
            let policy = TrustCenter.policyURL(dataRoot: door.dataRoot)
            basis.trust = try signature([policy.deletingLastPathComponent()], accessOnly: true) + "|" + signature([policy])
        case .embedding:
            guard let state = await memory?.embeddingRuntimeSnapshot() else { return basis }
            basis.embedding = MemoryManagerLane.fingerprint([
                state.requestedBackend, state.effectiveBackend, state.modelId, String(state.dimensions),
                state.embeddingEpoch ?? "", String(state.coreMLResourcesAvailable), String(state.coreMLLoaded),
                String(state.modelLoadable), state.lastLoadError ?? "", state.lastLoadedAt ?? "",
                String(state.loadCount), String(state.unloadCount),
            ])
        case .record:
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            let bytes = try encoder.encode([try JSONDecoder().decode(JSONValue.self, from: encoder.encode(moment.input)), moment.meaning])
            basis.record = SHA256Hex.of(bytes)
        }
        return basis
    }

    func readBasis(_ moment: CognitiveLivedMoment, cause: OwedCause, door: LivedMomentDoor,
                   route admitted: String?? = nil) async -> OwedBasis? {
        do { return try await owedBasis(moment, cause: cause, door: door, route: admitted) }
        catch {
            stillOwed(moment.id, "The \(cause.rawValue) dependency could not be read: \(error.localizedDescription)")
            return nil
        }
    }

    private func needsModelWait(_ cause: OwedCause, moment: CognitiveLivedMoment, saved: RecoveryCheckpoint) -> Bool {
        guard saved.judgment == nil, saved.captures == nil else { return false }
        guard let meaning = moment.meaning else { return true }
        guard cause == .provider || cause == .desk else { return false }
        guard let judgment = Self.decodedMeaning(meaning), saved.priorMatchingRejection == nil,
              moment.partProgress[.promises]?.settled != true else { return false }
        return judgment.promises?.isEmpty == false
    }

    public func owedMomentCount(dataRoot: URL) async -> Int? {
        guard let door, door.dataRoot.standardizedFileURL == dataRoot.standardizedFileURL else { return nil }
        return await door.waiting()?.count
    }

    public func heldMoments(dataRoot: URL) async -> (count: Int, since: Date, why: String, steeredBy: [String]?)? {
        guard let door, door.dataRoot.standardizedFileURL == dataRoot.standardizedFileURL, let rows = await door.waiting() else { return nil }
        let held = rows.compactMap { row in checkpoint(row).wait.map { (row: row, why: $0.words) } }
        guard let first = held.min(by: { $0.row.acceptedAt < $1.row.acceptedAt }) else { return nil }
        let turns = held.map(\.row.input?.turn), known = turns.allSatisfy { $0?.carriedSources != nil }
        return (held.count, first.row.acceptedAt, first.why,
                known ? Set(turns.flatMap { ($0?.carriedSources ?? []) + ($0?.elevatedSources ?? []) }).sorted() : nil)
    }

    public func drainHeldAtIdle(isIdle: @escaping @Sendable () async -> Bool) async {
        guard let door else { return }
        await drainOwedRows(door: door, isIdle: isIdle)
    }

    public func drainOwedMomentsAtWake() async {
        guard let door else { return }
        await drainOwedRows(door: door, isIdle: heldDrainIsIdle)
    }

    public func drainOwedAtNight(dataRoot: URL) async {
        guard let door, door.dataRoot.standardizedFileURL == dataRoot.standardizedFileURL else { return }
        await drainOwedRows(door: door, isIdle: heldDrainIsIdle, joining: true)
    }

    private func drainOwedRows(door: LivedMomentDoor, isIdle: (@Sendable () async -> Bool)?,
                               joining: Bool = false) async {
        if !joining, owedDrain != nil {
            owedDrainAsked = true
            return
        }
        while let running = owedDrain {
            _ = await running.value
            guard !Task.isCancelled else { return }
        }
        guard !stopped, !Task.isCancelled else { return }
        let previous = observationTail
        let id = UUID()
        observationID = id
        let operation = Task {
            defer {
                self.owedDrain = nil
                self.liveOperations[id] = nil
                if observationID == id { observationTail = nil; observationID = nil }
            }
            _ = await previous?.value
            var attempted = Set<String>(), exhausted = false
            while true {
                if owedDrainAsked {
                    owedDrainAsked = false
                    attempted = []
                }
                var more = false
                exhausted = false
                if !stopped, !Task.isCancelled, let memory, await isIdle?() ?? true, pendingLiveObservations == 0 {
                    more = await askOwedMoments(memory: memory, door: door, attempted: &attempted)
                    exhausted = !more
                }
                guard more || owedDrainAsked, !stopped, !Task.isCancelled else { break }
            }
            if exhausted { judgedAll() }
            return AdaptiveMemoryObservation(proposals: [], extraction: .init(candidates: [], semanticStatus: .skipped))
        }
        observationTail = operation
        liveOperations[id] = operation
        owedDrain = operation
        _ = await withTaskCancellationHandler {
            await operation.value
        } onCancel: {
            operation.cancel()
        }
    }

    @discardableResult
    private func askOwedMoments(memory: MemoryStore, door: LivedMomentDoor,
                               attempted: inout Set<String>) async -> Bool {
        guard let unlived = await door.unlived() else { return false }
        let rows = unlived.filter { !inFlightMoments.contains($0.id) && !attempted.contains($0.id) }
        var due: [(moment: CognitiveLivedMoment, promiseMatchingHeld: Bool)] = []
        for row in rows {
            let saved = checkpoint(row)
            if let route = recoveries[row.id]?.route {
                do {
                    try await keepCheckpoint(row.id, saved, door: door, answered: route)
                    return true
                } catch {
                    attempted.insert(row.id)
                    stillOwed(row.id, error.localizedDescription)
                    continue
                }
            }
            var matchingHeld = false
            if let wait = saved.wait, needsModelWait(wait.cause, moment: row, saved: saved) {
                let basis = await readBasis(row, cause: wait.cause, door: door)
                if basis.map({ wait.changed(to: $0) }) != true {
                    guard row.meaning != nil,
                          AfterTurnPart.allCases.contains(where: {
                              $0 != .promises && row.partProgress[$0]?.settled != true
                                  && ($0 != .leaned || row.meaning.flatMap(Self.decodedMeaning)?.accepted(.leaned) == true)
                          })
                    else { continue }
                    matchingHeld = true
                }
            }
            due.append((row, matchingHeld))
        }
        for (moment, matchingHeld) in due {
            guard !Task.isCancelled, !stopped else { return false }
            guard moment.kind == "turn", let turn = moment.input?.turn else {
                attempted.insert(moment.id)
                stillOwed(moment.id, "The owed moment has no recorded turn input.")
                continue
            }
            var saved = checkpoint(moment)
            if saved.wait != nil, !matchingHeld {
                if moment.meaning != nil, saved.matchingRejection == nil { saved.matchingRejection = saved.priorMatchingRejection }
                saved.wait = nil
                do { try await keepCheckpoint(moment.id, saved, door: door) }
                catch {
                    attempted.insert(moment.id)
                    stillOwed(moment.id, error.localizedDescription)
                    continue
                }
            }
            if let judgment = saved.judgment {
                attempted.insert(moment.id)
                guard let value = Self.encodedMeaning(judgment) else {
                    stillOwed(moment.id, "The retained judgment could not be encoded.")
                    continue
                }
                if await door.meant(moment.id, value, nil) {
                    var kept = saved
                    kept.judgment = nil
                    kept.wait = nil
                    do { try await keepCheckpoint(moment.id, kept, door: door) }
                    catch { stillOwed(moment.id, error.localizedDescription) }
                    attempted.remove(moment.id)
                    return true
                }
                stillOwed(moment.id, "The retained judgment could not be written.")
                continue
            }
            let stored = moment.meaning.flatMap(Self.decodedMeaning)
            if moment.meaning != nil, stored == nil {
                attempted.insert(moment.id)
                stillOwed(moment.id, "The recorded meaning is unreadable.")
                continue
            }
            attempted.insert(moment.id)
            if stored == nil, memoryManager == nil {
                stillOwed(moment.id, "The memory judgment owner is unavailable.")
                continue
            }
            await settleOwed(moment, turn: turn, meaning: stored, memory: memory, door: door, promiseMatchingHeld: matchingHeld)
            judged(moment.id)
            return true
        }
        return false
    }

    func waitForChange(_ id: String, since basis: OwedBasis?, cause: OwedCause, words: String) async {
        guard let door else { return }
        do {
            guard let moment = await door.moment(id) else { return }
            var saved = checkpoint(moment)
            if !needsModelWait(cause, moment: moment, saved: saved) {
                if let prior = saved.wait, !needsModelWait(prior.cause, moment: moment, saved: saved) {
                    saved.wait = nil
                    try await keepCheckpoint(id, saved, door: door)
                }
                return
            }
            guard let basis else {
                stillOwed(id, "\(words) No readable \(cause.rawValue) repair basis was recorded; the work remains due.")
                return
            }
            saved.wait = OwedDependence(cause: cause, words: words, basis: basis)
            try await keepCheckpoint(id, saved, door: door)
        } catch { stillOwed(id, error.localizedDescription) }
    }

    private func settleOwed(_ moment: CognitiveLivedMoment, turn: CognitiveMomentTurn,
                            meaning: AfterTurnInterpretation?,
                            memory: MemoryStore, door: LivedMomentDoor, promiseMatchingHeld: Bool) async {
        inFlightMoments.insert(moment.id)
        let result = await replayRecorded(moment, turn: turn, dataRoot: door.dataRoot, memory: memory,
            meaning: meaning, retryJudgment: true, promiseMatchingHeld: promiseMatchingHeld)
        inFlightMoments.remove(moment.id)
        guard !Task.isCancelled, result.extraction.failure?.reason != .cancelled else { return }
        let after = await door.moment(moment.id)
        let unfinished = after.map { $0.state != .lived && $0.state != .refused } ?? true
        if meaning == nil || meaning?.rejections?.isEmpty == false {
            let judged = after?.meaning.flatMap(Self.decodedMeaning) ?? result.interpretation
            Self.whyInterpretation(turn: turn.turnId ?? turn.runId ?? turn.messageId ?? moment.id, session: turn.sessionId,
                surface: turn.surface, route: TurnEnvelope.fromPersistedMetadata(turn.envelope)?.replyRoute,
                outcome: !unfinished ? ([.skipped, .emptyInput].contains(result.extraction.semanticStatus)
                        ? "settled with nothing to judge" : "judged while the agent was idle")
                    : after?.meaning != nil ? "judged while the agent was idle; some parts remain owed"
                    : "left owed: " + (result.extraction.failure?.localizedDescription ?? "no judgment was made; due on the next drain"),
                heldTurn: nil, decided: judged,
                recalled: !unfinished || after?.partProgress[.leaned]?.settled == true ? judged?.recalled : nil)
        }
        guard result.extraction.failure != nil || result.stagingFailed || unfinished else {
            recoveries[moment.id] = nil
            return
        }
        stillOwed(moment.id, result.extraction.failure?.localizedDescription ?? "The fold remains owed.")
    }

    func replayRecorded(_ moment: CognitiveLivedMoment, turn: CognitiveMomentTurn, dataRoot: URL,
                                memory: MemoryStore,
                                meaning: AfterTurnInterpretation? = nil, retryJudgment: Bool = false,
                                promiseMatchingHeld: Bool = false) async -> AdaptiveMemoryObservation {
        let id = turn.turnId.flatMap { $0.isEmpty ? nil : $0 } ?? moment.id
        let run = turn.runId.flatMap { $0.isEmpty ? nil : $0 } ?? moment.id
        let checkpoint = PeerDataTaint(dataRoot: dataRoot, restoring: turn.carriedSources ?? [PeerDataTaint.unrecorded],
                                       elevated: turn.elevatedSources ?? [])
        var held = Turn(admitting: dataRoot, id: id, run: run, session: turn.sessionId)
        held.peerSteering = checkpoint
        held.envelope = TurnEnvelope.fromPersistedMetadata(turn.envelope)
        held.afterTurnOrigin = turn.origin
        held.messageAttribution = turn.attribution
        held.careWakes = turn.careWakes ?? []
        let recoveryTurn = held
        return await TurnTraceContext.$turnId.withValue(recoveryTurn.id) {
            func pass(retry: Bool) async -> AdaptiveMemoryObservation {
                await interpretMemoryManager(memory: memory,
                    userMessage: turn.user, assistantMessage: turn.assistant,
                    sessionId: turn.sessionId, surface: turn.surface, origin: turn.origin,
                    turnId: turn.turnId,
                    momentID: moment.id, turn: recoveryTurn, senseReads: nil, storedMeaning: meaning, held: true, retryJudgment: retry,
                    promiseMatchingHeld: promiseMatchingHeld)
            }
            if retryJudgment, let meaning, meaning.rejections?.isEmpty == false,
               AfterTurnPart.allCases.contains(where: { meaning.accepted($0) && moment.partProgress[$0]?.settled != true }) {
                let applied = await pass(retry: false)
                if Task.isCancelled { return applied }
                var retried = await pass(retry: true)
                retried.stagingFailed = retried.stagingFailed || applied.stagingFailed
                return retried
            }
            return await pass(retry: retryJudgment)
        }
    }

    func stillOwed(_ id: String, _ why: String) {
        nativeLog("memory: moment %@ is still to be judged: %@", id, why)
    }

}
