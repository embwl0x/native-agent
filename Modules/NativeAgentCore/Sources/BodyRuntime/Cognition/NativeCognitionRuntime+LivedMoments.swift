import Foundation
import MindCore
import SenseCore
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `NativeCognitionRuntime+LivedMoments.swift` | Journal owed moments, readmit them and repair checked reads |

extension NativeCognitionRuntime {
    func livedMomentDoor() -> LivedMomentDoor {
        LivedMomentDoor(
            dataRoot: dataRoot,
            saveRecovery: { [weak self] id, value in
                guard let store = await self?.cognitiveStore else {
                    throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey: "The cognition store is unavailable."])
                }
                try await store.saveMomentRecovery(id, recovery: value)
            },
            routeAnswer: { [weak self] route in
                guard let store = await self?.cognitiveStore else {
                    throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey: "The cognition store is unavailable."])
                }
                return try await store.momentRouteAnswer(route)
            },
            recordAnswer: { [weak self] id, route in
                guard let store = await self?.cognitiveStore else {
                    throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey: "The cognition store is unavailable."])
                }
                try await store.recordMomentAnswer(id, route: route)
            },
            recordOwed: { [weak self] turn in await self?.recordOwedMoment(turn) },
            prepare: { [weak self] id, origin, reply in
                guard let self else { throw LivedMomentPreparationFailure.local("The cognition runtime is unavailable.") }
                return try await self.prepareMoment(id, origin: origin, reply: reply)
            },
            meant: { [weak self] id, meaning in await self?.markMomentMeant(id, meaning: meaning) ?? false },
            lived: { [weak self] id in await self?.settleMoment(id, as: .lived) },
            refuse: { [weak self] id, reason in await self?.settleMoment(id, as: .refused, reason: reason) },
            unlived: { [weak self] in await self?.unlivedMoments() },
            moment: { [weak self] id in
                await self?.readMoment(id)
            }
        )
    }

    /// Journal identity is the turn's `momentID`. A moment judged for settlement alone has no mind share: it is recorded facts-only, with no
    /// admission. Failure to record leaves repair owed; an unrecorded turn cannot fold.
    func recordOwedMoment(_ turn: CognitiveMomentTurn) async -> String? {
        await bootstrap()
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
        // A turn whose held entry is gone (a restart between its row and its reply) is admitted again from its saved row.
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

    /// Keep the judgment's caring evidence on its journal entry so the fold needs no second sealed-request store.
    func prepareMoment(_ id: String, origin: AfterTurnOrigin, reply: String) async throws -> AfterTurnContext {
        await bootstrap()
        guard let cognitiveStore, var row = await readMoment(id),
              row.state == .owed || row.state == .meant else {
            if Task.isCancelled { throw CancellationError() }
            throw LivedMomentPreparationFailure.local("The recorded moment is unavailable for context preparation.")
        }
        if row.input?.factsOnly == true {
            throw LivedMomentPreparationFailure.record("A facts-only moment has no cognition context to prepare.")
        }
        do { try await admitAgain(&row, store: cognitiveStore) } catch {
            await noteMomentReadFailed(id, why: "re-read admission not saved: \(error)")
            throw LivedMomentPreparationFailure.local("The turn's admission could not be saved: \(error.localizedDescription)")
        }
        guard let record = row.input?.deferred else {
            if Task.isCancelled { throw CancellationError() }
            await noteMomentReadFailed(id, why: "ordinary turn context is unavailable")
            throw LivedMomentPreparationFailure.record("The recorded turn context is unavailable; repair its input.")
        }
        let context: AfterTurnContext
        do {
            context = try await substrate.afterTurnContext(record: record,
                exchange: row.state == .owed ? origin.userMessage + "\n" + reply : nil,
                careWakes: row.input?.turn?.isCareWake == true ? row.input?.turn?.careWakes ?? [] : [])
        } catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            RepairOwed.owe(dataRoot, id: "moment-context:" + id, kind: .run,
                operation: "cognition.moment.context:" + id, owner: "memory/embedding",
                words: "This moment's care context is unavailable: \(error.localizedDescription)",
                tap: "Repair the embedding owner in Settings → Memory. The moment remains owed.")
            throw LivedMomentPreparationFailure.embedding(error.localizedDescription)
        }
        if row.state == .owed {
            row.input?.deferred?.caring = context.caring
            do { try await cognitiveStore.saveMoment(row) } catch {
                await noteMomentReadFailed(id, why: "caring request not saved: \(error)")
                throw LivedMomentPreparationFailure.local("The caring request could not be saved: \(error.localizedDescription)")
            }
        }
        RepairOwed.settle(dataRoot, operation: "cognition.moment.read:" + id, evidence: .init(source: "lived_moments", id: id))
        RepairOwed.settle(dataRoot, operation: "cognition.moment.context:" + id, evidence: .init(source: "lived_moments", id: id))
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
            catch { await noteMomentReadFailed(row.id, why: "re-read admission not saved: \(error)") }
        }
    }

    private func readmission(_ turn: CognitiveMomentTurn) async -> CognitiveDeferredTurnRecord? {
        guard let messageId = turn.messageId, !messageId.isEmpty,
              let event = await SwiftNativeChatOrchestrationClient.savedUserRowEvent(
                dataRoot: dataRoot, sessionId: turn.sessionId, messageId: messageId),
              turn.runId == nil || event.metadata["runId"] == turn.runId.map(JSONValue.string) else { return nil }
        return await substrate.admission(of: event)
    }

    /// Persist meaning before applying it so interrupted folds can resume without another model judgment.
    func markMomentMeant(_ id: String, meaning: JSONValue) async -> Bool {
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
        if row.state == .meant { return row.meaning.map(current) == current(meaning) }
        guard row.state == .owed, row.meaning == nil,
              row.input?.deferred != nil || row.input?.factsOnly == true else { return false }
        row.meaning = current(meaning)
        row.state = .meant
        do {
            try await cognitiveStore.saveMoment(row)
            return true
        } catch {
            nativeLog("cognition: moment %@ meaning not recorded: %@", id, String(describing: error))
            return false
        }
    }

    /// Drop settled payloads but retain identity for deduplication.
    func settleMoment(_ id: String, as state: CognitiveMomentState, reason: String? = nil) async {
        if state == .lived {
            guard let row = await readMoment(id), row.state == .meant,
                  row.input?.factsOnly == true || (row.input?.deferred != nil && row.foldSeq != nil
                    && row.input?.folded == row.foldSeq) else { return }
        }
        do { try await cognitiveStore?.settleMoment(id, as: state, reason: reason) } catch {
            nativeLog("cognition: moment %@ not settled %@: %@", id, state.rawValue, String(describing: error))
        }
    }

    /// Refuse moments from another life so backup restoration cannot replay old effects into a new one.
    func unlivedMoments() async -> [CognitiveLivedMoment]? {
        await bootstrap()
        let life: String
        do { life = try DataRootLife.current(in: dataRoot) } catch {
            await noteMomentReadFailed("journal.life", why: String(describing: error))
            return nil
        }
        guard let rows = await readMoments(states: [.owed, .meant]) else { return nil }
        var live: [CognitiveLivedMoment] = []
        for row in rows where row.kind == "turn" {
            if row.life == life { live.append(row) } else { await settleMoment(row.id, as: .refused, reason: "another life") }
        }
        return live
    }

    /// The mind's own work after a reply and at night reads cares through the warm embedder, so it warms the one it needs and awaits that load
    /// by its own completion: a cold model is loaded, never a reason that work stays owed. A live turn's preparation never loads it.
    public func warmEmbedderForOwnWork() async throws {
        guard await substrate.configurationSnapshot().enabled else { return }
        try await SwiftNativeMemoryV2.resolvedOwner(dataRoot: dataRoot).warmUpEmbedder()
    }

    /// Retain settled identity beyond redelivery while bounding journal growth; unsettled rows never expire.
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

    /// An unrecorded turn cannot change the agent; retain a named repair obligation and still attempt its receipt.
    func noteMomentUnrecorded(_ id: String, why: String) async {
        nativeLog("cognition: lived moment %@ not recorded, not folded: %@", id, why)
        RepairOwed.owe(dataRoot, id: "cognition.moment.unrecorded:" + id, kind: .run,
            evidence: [.init(source: "lived_moments", id: id)],
            operation: "cognition.moment.unrecorded", owner: "cognition",
            words: "A settled turn (\(id)) could not be recorded in the agent's journal, so it has not changed the agent: \(String(why.prefix(240)))")
        await substrate.recordReceipt(kind: "lived_moment.unrecorded", payload: .object([
            "moment": .string(id), "why": .string(String(why.prefix(240))),
        ]))
    }

    /// Wrong-shaped stored meaning is damage, never permission to judge again.
    private func checkedMeaning(_ row: CognitiveLivedMoment) async throws -> CognitiveLivedMoment? {
        if let meaning = row.meaning, AdaptiveMemoryPromoter.decodedMeaning(meaning) == nil {
            try await cognitiveStore?.refuseUnreadableMoment(row.id, why: "meaning_json: invalid interpretation shape")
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
            // A cancelled read failed nothing; the moment stays owed and owes no repair.
            if error is CancellationError || Task.isCancelled { return nil }
            await noteMomentReadFailed(id, why: String(describing: error))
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
            await noteMomentReadFailed("journal", why: String(describing: error))
            return nil
        }
    }

    func noteMomentReadFailed(_ id: String, why: String) async {
        nativeLog("cognition: moment %@ unavailable, left unsettled: %@", id, why)
        RepairOwed.owe(dataRoot, id: "cognition.moment.read:" + id, kind: .run,
            evidence: [.init(source: "lived_moments", id: id)],
            operation: "cognition.moment.read:" + id, owner: "cognition",
            words: "Journal read or preparation failed for \(id); no mind settlement is proven: \(why)",
            tap: "Settings → Doctor")
    }

    /// A moment that lived was read, and a journal that reads has been read: neither owes a read repair.
    /// Paid at opening, because settlement is a queued write that a quit can lose.
    func settleReadRepairsAlreadyPaid() async {
        guard let cognitiveStore, let open = try? await ExperienceStore.at(dataRoot).open() else { return }
        let prefix = "cognition.moment.read:"
        for operation in Set(open.filter(RepairOwed.isOwed).compactMap { RepairDebt($0).operation })
        where operation.hasPrefix(prefix) {
            let id = String(operation.dropFirst(prefix.count))
            let read: Bool
            if id == "journal" { read = await readMoments(states: [.owed, .meant]) != nil }
            else { read = (try? await cognitiveStore.loadMoment(id))?.state == .lived }
            if read { RepairOwed.settle(dataRoot, operation: operation, evidence: .init(source: "lived_moments", id: id)) }
        }
    }
}
