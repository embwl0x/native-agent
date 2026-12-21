import Foundation
import MindCore
import SenseCore
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `NativeCognitionRuntime+MomentFolding.swift` | Sequence and settle cognition parts, and resume interrupted folds |

extension NativeCognitionRuntime {
    func foldTurnMoment(_ context: AfterTurnContext, momentID: String, parts: [AfterTurnPart]) async -> Bool {
        await bootstrap()
        try? await warmEmbedderForOwnWork()
        await enterDoor()
        defer { leaveDoor() }
        return await foldInsideDoor(context, momentID: momentID, eligible: parts)
    }

    func enterDoor() async {
        while doorHeld {
            let done = doorDone
            await Task { await done.park() }.value
        }
        doorHeld = true
    }

    func leaveDoor() {
        doorHeld = false
        doorDone.resume()
        doorDone = ScopedWaiter()
    }

    private func foldInsideDoor(_ context: AfterTurnContext, momentID: String, eligible: [AfterTurnPart]) async -> Bool {
        guard let cognitiveStore,
              var row = await readMoment(momentID), row.state == .meant,
              let interpretation = row.meaning.flatMap(AdaptiveMemoryPromoter.decodedMeaning),
              let record = row.input?.deferred else { return false }
        do {
            if row.foldSeq != nil, AfterTurnPart.cognition.allSatisfy({ row.partProgress[$0] == nil }) {
                try await cognitiveStore.separateLegacyFold(momentID)
                guard let updated = await readMoment(momentID) else { return false }
                row = updated
            }
        } catch {
            await noteMomentReadFailed(momentID, why: "The old fold progress could not be separated: \(error)")
            return false
        }

        let parts = eligible.filter { interpretation.accepted($0) && row.partProgress[$0]?.settled != true }
        var saved = true
        var pending: Set<UInt64>? = nil
        var heardVector: CognitiveSubstrate.HeardVector?
        for part in parts {
            let begun = row.partProgress[part]?.sequence != nil
            if Task.isCancelled { return false }
            if part == .cares, !interpretation.validCareShares(turn: row.input?.turn) {
                await noteMomentReadFailed(momentID, why: "A retained care share needs a nonzero move and an exact quote from the reply to the user.")
                saved = false
                continue
            }
            if part == .caring, context.caring != nil, row.input?.turn?.turnId?.isEmpty != false {
                await noteMomentReadFailed(momentID, why: "The caring appraisal has no heard turn identity.")
                saved = false
                continue
            }
            do {
                let legacy = row.partProgress[part]?.legacy == true
                if !legacy, pending == nil { pending = try await cognitiveStore.pendingFoldSequences(life: row.life) }
                guard let seq = try await cognitiveStore.beginFold(momentID, part: part) else { continue }
                if !legacy { pending?.insert(seq) }
                if !begun, part == .caring, let request = context.caring, let heard = row.input?.turn?.turnId,
                   let verdict = interpretation.caring {
                    await caringReceiptLog.record(request, heard: heard, model: interpretation.model,
                        surface: interpretation.surface, verdict: verdict)
                }
                let stamp = CognitiveFoldStamp(sequence: seq, pending: legacy ? nil : pending)
                if await applyMomentFold(context, record: record, row: row, interpretation: interpretation, part: part, stamp: stamp,
                                         heardVector: &heardVector) {
                    try await saveFoldParts([part], for: momentID, store: cognitiveStore)
                    pending?.remove(seq)
                } else { saved = false }
            } catch {
                await noteMomentReadFailed(momentID, why: "The \(part.rawValue) fold could not settle: \(error)")
                saved = false
            }
        }
        return saved
    }

    private func saveFoldParts(_ parts: [AfterTurnPart], for id: String, store: CognitiveSQLiteStore) async throws {
        try await settle { try await store.settleMomentParts(id, parts) }
    }

    private func applyMomentFold(_ context: AfterTurnContext, record: CognitiveDeferredTurnRecord, row: CognitiveLivedMoment,
                                 interpretation: AfterTurnInterpretation, part: AfterTurnPart, stamp: CognitiveFoldStamp,
                                 heardVector: inout CognitiveSubstrate.HeardVector?) async -> Bool {
        let turn = row.input?.turn
        var appraisal = part == .affect ? interpretation.affect : nil
        if let quote = appraisal?.feeling?.quote {
            let reply = turn?.assistant.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let inReply = MemoryManagerPromise.quoted(quote, in: interpretation.quoteText(reply))
            let inIncoming = !interpretation.appAuthored
                && MemoryManagerPromise.quoted(quote, in: interpretation.quoteText(turn?.asked ?? ""))
            if turn?.isCareWake == true || turn?.settlesOnly == true || (!inReply && !inIncoming) {
                appraisal?.feeling = nil
            }
        }
        let steering = turn.flatMap { turn in turn.carriedSources.map { $0 + (turn.elevatedSources ?? []) } }
        let mind = await substrate.foldTurn(
            context, record: record, incoming: turn?.asked, appraisal: appraisal,
            caring: part == .caring ? interpretation.caring : nil,
            cares: part == .cares ? interpretation.cares ?? [] : [],
            appAuthored: interpretation.appAuthored, steering: steering, stamp: stamp, momentID: row.id)
        if part == .affect, mind.saved { heardVector = mind.heard }
        if part == .cares, mind.saved, context.careWakes.isEmpty, let heard = turn?.turnId, steering?.isEmpty == true {
            do { try await substrate.touchOpenQuestions(heard: record.event, source: heard, epoch: context.mindEpoch, vector: heardVector) }
            catch { return false }
        }
        if part == .cares { await caresSourceChanged() }
        var reaction: SomaticSignal?
        if !mind.reaction.isEmpty {
            var enriched = mind.event
            enriched.metadata.merge(mind.reaction) { _, new in new }
            reaction = CognitiveSomaticSignals.signal(from: enriched, id: UUID())
        }
        guard mind.saved else { return false }
        return await foldBody(OrganismTurnFold(
            stamp: stamp, epoch: context.bodyEpoch, caring: mind.caring, caringWindow: mind.caringWindow,
            caringWhy: mind.caringWhy, reaction: reaction,
            correctionConfidence: reaction != nil && mind.event.sourceClass == .userStated ? 0.03 : 0))
    }

    private func foldBody(_ fold: OrganismTurnFold) async -> Bool {
        guard !fold.isEmpty else { return true }
        let outcome = await organismKernel.foldTurn(fold)
        let tenderness = { await self.organismKernel.snapshot().chemicalState.tenderness }
        switch outcome {
        case .refused:
            if let reading = fold.caring {
                await caringReceiptLog.amendReceipt(session: reading.session, turn: reading.turn,
                                                       outcome: .refused, tendernessAfter: await tenderness())
            }
            return true
        case .forgotten:
            if let reading = fold.caring {
                await caringReceiptLog.amendReceipt(session: reading.session, turn: reading.turn,
                                                       outcome: .forgotten, tendernessAfter: await tenderness())
            }
            return true
        case .alreadyLived:
            break
        case .lived(let caring):
            if let caring, let reading = fold.caring {
                await caringReceiptLog.amendReceipt(session: reading.session, turn: reading.turn,
                                                       outcome: caring, tendernessAfter: await tenderness())
            }
        }
        bodyReadOrder.write { cachedBodyRead = nil }
        let saved = await persistOrganismContinuity(reason: "lived moment")
        await substrate.adoptRecentDoses(await organismKernel.recentDoses())
        publishRuntimeChange(reason: "after_turn_interpretation")
        return saved
    }

    func refoldCutMoments() async {
        guard dataRoot.standardizedFileURL == PersistenceCore.defaultDataRoot().standardizedFileURL,
              let life = try? DataRootLife.current(in: dataRoot) else { return }
        guard let rows = await readMoments(states: [.meant]) else { return }
        var cuts: [(row: CognitiveLivedMoment, seq: UInt64, parts: [AfterTurnPart])] = []
        for row in rows where row.life == life && row.kind == "turn" {
            guard let seq = row.foldSeq else { continue }
            if AfterTurnPart.cognition.allSatisfy({ row.partProgress[$0] == nil }) {
                cuts.append((row, seq, AfterTurnPart.cognition))
            } else {
                for part in AfterTurnPart.cognition {
                    guard let progress = row.partProgress[part], !progress.settled, let seq = progress.sequence else { continue }
                    cuts.append((row, seq, [part]))
                }
            }
        }
        for cut in cuts.sorted(by: { $0.seq < $1.seq }) {
            let row = cut.row
            guard let record = row.input?.deferred else { continue }
            do {
                let context = try await substrate.afterTurnContext(record: record,
                    careWakes: row.input?.turn?.isCareWake == true ? row.input?.turn?.careWakes ?? [] : [])
                _ = await foldInsideDoor(context, momentID: row.id, eligible: cut.parts)
            } catch {
                RepairOwed.owe(dataRoot, id: "moment-context:" + row.id, kind: .run,
                    operation: "cognition.moment.context:" + row.id, owner: "memory/embedding",
                    words: "This recorded moment's care context remains unavailable: \(error.localizedDescription)",
                    tap: "Repair the embedding owner in Settings → Memory. Its completed shares will not be repeated.")
            }
        }
    }
}
