import DeskCore
import Foundation
import MindCore
import SenseCore
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `NativeCognitionRuntime+LivedMoments.swift` | Journal owed moments, readmit them and settle their parts |

extension NativeCognitionRuntime {
    func livedMomentDoor() -> LivedMomentDoor {
        LivedMomentDoor(
            dataRoot: dataRoot,
            saveRecovery: { [weak self] id, value, route in
                guard let store = self?.cognitiveStore else {
                    throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey: "The cognition store is unavailable."])
                }
                try await store.saveMomentRecovery(id, recovery: value, answered: route)
            },
            routeAnswer: { [weak self] route in
                guard let store = self?.cognitiveStore else {
                    throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey: "The cognition store is unavailable."])
                }
                return try await store.momentRouteAnswer(route)
            },
            recordOwed: { [weak self] turn in await self?.recordOwedMoment(turn) },
            prepare: { [weak self] id, origin, reply, judging in
                guard let self else { throw LivedMomentPreparationFailure.local("The cognition runtime is unavailable.") }
                return try await self.prepareMoment(id, origin: origin, reply: reply, judging: judging)
            },
            meant: { [weak self] id, meaning, route in await self?.markMomentMeant(id, meaning: meaning, answered: route) ?? false },
            settlePart: { [weak self] id, part in
                guard let store = self?.cognitiveStore else { throw CognitivePersistenceError.storeUnavailable }
                try await store.settleMomentParts(id, [part])
            },
            stillShown: { [weak self] memories, surface in
                guard let self else { return [:] }
                return try await self.contextFlow.stillShown(memories, surface: surface)
            },
            markRecalled: { [weak self] id, turn, session, surface, use in
                guard let self else { throw CognitivePersistenceError.storeUnavailable }
                try await self.contextFlow.recordRecallUse(use, surface: surface, sessionID: session, momentID: id, turnID: turn)
            },
            lived: { [weak self] id in await self?.settleMoment(id, as: .lived) },
            refuse: { [weak self] id, reason in await self?.settleMoment(id, as: .refused, reason: reason) },
            waiting: { [weak self] in await self?.waitingMoments() },
            unlived: { [weak self] in await self?.unlivedMoments() },
            moment: { [weak self] id in
                await self?.readMoment(id)
            }
        )
    }

    private func roundWithUser(_ turn: CognitiveMomentTurn) async {
        guard let handle = WorkConversation.handle(turn.sessionId), turn.originPrincipal == "person", let id = turn.turnId else { return }
        do {
            var round = await WorkRound.read(turn.sessionId, turn: id, as: nil, stopped: false, dataRoot: dataRoot)
            guard round.outcome != .nothing else { return }
            if let run = turn.runId, ChatCancelFlag.hasStopIntent(dataRoot: dataRoot, sessionId: turn.sessionId, runId: run) {
                round = round.stopped()
            }
            if try await MyQueue.handled(handle, moments: [], by: id, admitted: nil, round: round, store: DeskStore(dataRoot: dataRoot)) {
                await startPursuitRefresh()
            }
        } catch { nativeLog("[work] how the user's round on %@ ended could not be read: %@", handle, error.localizedDescription) }
    }

    func recordOwedMoment(_ turn: CognitiveMomentTurn) async -> String? {
        await bootstrap()
        await roundWithUser(turn)
        guard let id = turn.momentID else { return nil }
        guard let cognitiveStore else {
            await noteMomentUnrecorded(id, why: "the cognition store is unavailable")
            return nil
        }
        let life: String
        do { life = try DataRootLife.current(in: dataRoot) } catch {
            await noteMomentUnrecorded(id, why: "the data root's life is unreadable: \(error.localizedDescription)")
            return nil
        }
        let settlesOnly = turn.settlesOnly == true
        var deferred: CognitiveDeferredTurnRecord?
        let held: CognitiveDeferredTurnRecord?
        if !settlesOnly, let origin = turn.origin { held = await substrate.deferredTurnRecord(origin: origin) }
        else { held = nil }
        let admission: CognitiveDeferredTurnRecord?
        if let held { admission = held } else if !settlesOnly, !turn.isCareWake { admission = await readmission(turn) } else { admission = nil }
        let current = await substrate.forgettingEpochs()
        if turn.isCareWake, let messageId = turn.messageId {
            let event = CognitiveEvent(id: id, kind: .userMessageReceived,
                subject: CognitiveSubjectReference(type: "turn", id: messageId),
                sourceClass: .observed, occurredAt: turn.occurredAt ?? now(),
                summary: turn.asked,
                metadata: ["messageId": .string(messageId), "sessionId": .string(turn.sessionId)])
            deferred = CognitiveDeferredTurnRecord(event: event, caring: nil,
                mindEpoch: admission?.mindEpoch ?? current.mind, bodyEpoch: admission?.bodyEpoch ?? current.body)
        } else { deferred = admission }
        let enabled = await substrate.configurationSnapshot().enabled
        let factsOnly = settlesOnly || !enabled
        let livedAt = turn.occurredAt ?? deferred?.event.occurredAt ?? now()
        let moment = CognitiveLivedMoment(
            id: id, life: life, kind: "turn", livedAt: livedAt, acceptedAt: now(), state: .owed,
            mindEpoch: deferred?.mindEpoch ?? current.mind, bodyEpoch: deferred?.bodyEpoch ?? current.body,
            input: CognitiveMomentInput(turn: turn, deferred: deferred, factsOnly: factsOnly ? true : nil))
        do {
            try await cognitiveStore.recordMoment(moment)
            if let held { await substrate.releaseDeferredTurn(held) }
            return id
        } catch {
            await noteMomentUnrecorded(id, why: String(describing: error))
            return nil
        }
    }

    func prepareMoment(_ id: String, origin: AfterTurnOrigin, reply: String, judging: Set<AfterTurnPart>) async throws -> AfterTurnContext {
        await bootstrap()
        await enterDoor()
        defer { leaveDoor() }
        guard let cognitiveStore, var row = await readMoment(id),
              row.state == .owed || row.state == .meant else {
            if Task.isCancelled { throw CancellationError() }
            throw LivedMomentPreparationFailure.local("The recorded moment is unavailable for context preparation.")
        }
        if row.input?.factsOnly == true {
            throw LivedMomentPreparationFailure.record("A facts-only moment has no cognition context to prepare.")
        }
        do { try await admitAgain(&row, store: cognitiveStore) } catch {
            noteMomentReadFailed(id, why: "re-read admission not saved: \(error)")
            throw LivedMomentPreparationFailure.local("The turn's admission could not be saved: \(error.localizedDescription)")
        }
        guard var record = row.input?.deferred else {
            if Task.isCancelled { throw CancellationError() }
            noteMomentReadFailed(id, why: "ordinary turn context is unavailable")
            throw LivedMomentPreparationFailure.record("The recorded turn context is unavailable; repair its input.")
        }
        if let author = origin.attribution, record.event.metadata["attribution"] == nil, row.input?.turn?.isCareWake != true {
            record.event.sourceClass = author.observationSource
            record.event.metadata["attribution"] = try JSONValue.fromEncodable(author)
            record.event.metadata[CognitiveCareProvenance.senderMetadataKey] = nil
            if let prior = record.caring, prior.relayed != (author.observationSource == .imported) {
                record.caring = CaringAppraisalRequest(userMessage: prior.userMessage, at: prior.at, context: prior.context,
                    relayed: author.observationSource == .imported, recentEncounters: prior.recentEncounters,
                    personName: author.personLabel, session: prior.session, turn: prior.turn)
            }
            row.input?.deferred = record
            do { try await cognitiveStore.saveMoment(row) } catch {
                noteMomentReadFailed(id, why: "speaker not saved: \(error)")
                throw LivedMomentPreparationFailure.local("Who was speaking could not be saved: \(error.localizedDescription)")
            }
        }
        let context: AfterTurnContext
        do {
            context = try await substrate.afterTurnContext(record: record,
                exchange: judging.contains(.cares) ? origin.userMessage + "\n" + reply : nil,
                refreshCaring: judging.contains(.caring),
                careWakes: row.input?.turn?.isCareWake == true ? row.input?.turn?.careWakes ?? [] : [])
        } catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            throw LivedMomentPreparationFailure.embedding(error.localizedDescription)
        }
        if judging.contains(.caring) {
            row.input?.deferred?.caring = context.caring
            do { try await cognitiveStore.saveMoment(row) } catch {
                noteMomentReadFailed(id, why: "caring request not saved: \(error)")
                throw LivedMomentPreparationFailure.local("The caring request could not be saved: \(error.localizedDescription)")
            }
        }
        return context
    }

    private func admitAgain(_ row: inout CognitiveLivedMoment, store: CognitiveSQLiteStore) async throws {
        guard row.input?.deferred == nil, row.input?.factsOnly != true, let turn = row.input?.turn, !turn.isCareWake,
              var record = await readmission(turn) else { return }
        record.mindEpoch = row.mindEpoch
        record.bodyEpoch = row.bodyEpoch
        row.input?.deferred = record
        try await store.saveMoment(row)
    }

    func admitOwedMomentsAgain() async {
        guard let cognitiveStore, let rows = await readMoments(states: [.owed]) else { return }
        for var row in rows {
            do { try await admitAgain(&row, store: cognitiveStore) }
            catch { noteMomentReadFailed(row.id, why: "re-read admission not saved: \(error)") }
        }
    }

    private func readmission(_ turn: CognitiveMomentTurn) async -> CognitiveDeferredTurnRecord? {
        guard let messageId = turn.messageId, !messageId.isEmpty,
              let event = await TurnRunner.savedUserRowEvent(
                dataRoot: dataRoot, sessionId: turn.sessionId, messageId: messageId),
              turn.runId == nil || event.metadata["runId"] == turn.runId.map(JSONValue.string) else { return nil }
        return await substrate.admission(of: event)
    }

    func markMomentMeant(_ id: String, meaning: JSONValue, answered route: String?) async -> Bool {
        await enterDoor()
        defer { leaveDoor() }
        guard let cognitiveStore, var row = await readMoment(id) else { return false }
        func current(_ meaning: JSONValue) -> JSONValue {
            guard case .object(var fields) = meaning, case .array(let cares)? = fields["cares"] else { return meaning }
            fields["cares"] = .array(cares.map { care in
                guard case .object(var entry) = care, let by = entry["by"]?.stringValue.flatMap(CognitiveCare.Mover.init(rawValue:)) else { return care }
                entry["by"] = .string(by.current.rawValue)
                return .object(entry)
            })
            return .object(fields)
        }
        if row.state == .meant {
            guard let prior = row.meaning, let saved = AdaptiveMemoryPromoter.decodedMeaning(prior),
                  let proposed = AdaptiveMemoryPromoter.decodedMeaning(meaning) else { return false }
            if current(prior) != current(meaning), saved.rejections != nil {
                guard let combined = AdaptiveMemoryPromoter.encodedMeaning(saved.adding(proposed)) else { return false }
                row.meaning = current(combined)
            } else if route == nil { return true }
        } else {
            guard row.state == .owed, row.meaning == nil,
                  row.input?.deferred != nil || row.input?.factsOnly == true else { return false }
            row.meaning = current(meaning)
        }
        row.state = .meant
        do {
            try await cognitiveStore.saveMoment(row, answered: route)
            return true
        } catch {
            nativeLog("cognition: moment %@ meaning not recorded: %@", id, String(describing: error))
            return false
        }
    }

    func settleMoment(_ id: String, as state: CognitiveMomentState, reason: String? = nil) async {
        if state == .lived {
            guard let row = await readMoment(id), row.state == .meant,
                  let meaning = row.meaning.flatMap(AdaptiveMemoryPromoter.decodedMeaning),
                  meaning.rejections?.isEmpty != false,
                  AfterTurnPart.allCases.allSatisfy({ row.partProgress[$0]?.settled == true }) else { return }
        }
        do { try await cognitiveStore?.settleMoment(id, as: state, reason: reason) } catch {
            nativeLog("cognition: moment %@ not settled %@: %@", id, state.rawValue, String(describing: error))
        }
        Fault.moved(.mind)
    }

    func waitingMoments() async -> [CognitiveLivedMoment]? {
        do {
            guard let cognitiveStore else { throw CognitivePersistenceError.storeUnavailable }
            return try await cognitiveStore.waitingMoments(life: DataRootLife.current(in: dataRoot))
        } catch {
            if error is CancellationError || Task.isCancelled { return nil }
            noteMomentReadFailed("journal", why: String(describing: error))
            return nil
        }
    }

    func unlivedMoments() async -> [CognitiveLivedMoment]? {
        await bootstrap()
        let life: String
        do { life = try DataRootLife.current(in: dataRoot) } catch {
            noteMomentReadFailed("journal.life", why: String(describing: error))
            return nil
        }
        guard let rows = await readMoments(states: [.owed, .meant]) else { return nil }
        var live: [CognitiveLivedMoment] = []
        for row in rows where row.kind == "turn" {
            if row.life == life { live.append(row) } else { await settleMoment(row.id, as: .refused, reason: "another life") }
        }
        return live
    }

    public func warmEmbedderForOwnWork() async throws {
        guard await substrate.configurationSnapshot().enabled else { return }
        try await MemoryStore.resolvedOwner(dataRoot: dataRoot).warmUpEmbedder()
    }

    static let settledMomentRetention: TimeInterval = 30 * 24 * 60 * 60

    func liveOwedMomentsAtWake() async {
        guard dataRoot.standardizedFileURL == PersistenceCore.defaultDataRoot().standardizedFileURL else { return }
        do {
            try await cognitiveStore?.pruneMoments(settledBefore: now().addingTimeInterval(-Self.settledMomentRetention))
        } catch {
            nativeLog("cognition: settled moments not pruned (next wake tries again): %@", String(describing: error))
        }
        await AdaptiveMemoryPromoter.shared.drainOwedMomentsAtWake()
    }

    func noteMomentUnrecorded(_ id: String, why: String) async {
        nativeLog("cognition: lived moment %@ not recorded, not folded: %@", id, why)
        await substrate.recordReceipt(kind: "lived_moment.unrecorded", payload: .object([
            "moment": .string(id), "why": .string(String(why.prefix(240))),
        ]))
    }

    private func checkedMeaning(_ row: CognitiveLivedMoment) async throws -> CognitiveLivedMoment? {
        guard let raw = row.meaning else { return row }
        guard let interpretation = AdaptiveMemoryPromoter.decodedMeaning(raw),
              row.partProgress.allSatisfy({ part, progress in
                  interpretation.accepted(part) || (progress.settled && progress.sequence == nil && interpretation.dropped?.contains(part) == true)
              }) else {
            try await cognitiveStore?.refuseUnreadableMoment(row.id, why: "meaning_json: invalid interpretation or part progress")
            return nil
        }
        return row
    }

    func readMoment(_ id: String) async -> CognitiveLivedMoment? {
        do {
            guard let cognitiveStore else { throw CognitivePersistenceError.storeUnavailable }
            guard let row = try await cognitiveStore.loadMoment(id) else { return nil }
            return try await checkedMeaning(row)
        } catch {
            if error is CancellationError || Task.isCancelled { return nil }
            noteMomentReadFailed(id, why: String(describing: error))
            return nil
        }
    }

    func readMoments(states: [CognitiveMomentState]) async -> [CognitiveLivedMoment]? {
        do {
            guard let cognitiveStore else { throw CognitivePersistenceError.storeUnavailable }
            var result: [CognitiveLivedMoment] = []
            for row in try await cognitiveStore.loadMoments(states: states) {
                if let checked = try await checkedMeaning(row) { result.append(checked) }
            }
            return result
        } catch {
            if error is CancellationError || Task.isCancelled { return nil }
            noteMomentReadFailed("journal", why: String(describing: error))
            return nil
        }
    }

    func noteMomentReadFailed(_ id: String, why: String) {
        nativeLog("cognition: moment %@ unavailable, left unsettled: %@", id, why)
    }
}
