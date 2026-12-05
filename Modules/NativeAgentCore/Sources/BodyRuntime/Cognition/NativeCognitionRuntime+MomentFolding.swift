import Foundation
import MindCore
import SenseCore
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `NativeCognitionRuntime+MomentFolding.swift` | Serialize mind and body folds and replay unfinished shares |

extension NativeCognitionRuntime {
    /// Assign each fold one sequence and apply it to substrate and body under the door; refolds skip pieces already stamped.
    /// Only fully landed or owner-refused shares settle the row; incomplete shares remain meant for another fold.
    /// Unrecorded turns cannot fold.

    func foldTurnMoment(_ context: AfterTurnContext, interpretation: AfterTurnInterpretation?,
                        momentID: String?) async -> Bool {
        await bootstrap()
        // A model that cannot load is named by the embedding owner, and the fold's care read then fails with its own cause and stays owed.
        try? await warmEmbedderForOwnWork()
        // Serialize folds with Clear, Reset and restore so another sequence cannot overtake a partially applied fold.
        await enterDoor()
        defer { leaveDoor() }
        return await foldInsideDoor(context, interpretation: interpretation,
                                    momentID: momentID)
    }

    func enterDoor() async {
        while doorHeld {
            let done = doorDone
            await Task { await done.park() }.value
        }
        doorHeld = true
    }

    /// Waiters must recheck ownership after the door is released.
    func leaveDoor() {
        doorHeld = false
        doorDone.resume()
        doorDone = ScopedWaiter()
    }

    /// The caller must already hold the door.
    func foldInsideDoor(_ context: AfterTurnContext, interpretation: AfterTurnInterpretation?,
                        momentID: String?) async -> Bool {
        guard let momentID, let cognitiveStore, let interpretation,
              var row = await readMoment(momentID), row.meaning != nil, row.state == .meant,
              let record = row.input?.deferred else { return false }
        if let seq = row.foldSeq, row.input?.folded == seq { return true }
        let seq: UInt64
        if row.foldSeq == nil, context.caring != nil, row.input?.turn?.turnId?.isEmpty != false {
            await noteMomentReadFailed(momentID, why: "The caring appraisal has no heard turn identity.")
            return false
        }
        do {
            guard let assigned = try await cognitiveStore.beginFold(momentID) else { return false }
            seq = assigned
        } catch {
            nativeLog("cognition: moment %@ fold not begun: %@", momentID, String(describing: error))
            return false
        }
        // A caring receipt reflects the first fold; refolds cannot rewrite or relabel it.
        if row.foldSeq == nil, let request = context.caring, let heard = row.input?.turn?.turnId {
            await caringReceiptLog.record(request, heard: heard, model: interpretation.model,
                surface: interpretation.surface, verdict: interpretation.caring)
        }
        let turn = row.input?.turn
        var appraisal = interpretation.affect
        if let quote = appraisal.feeling?.quote {
            let reply = turn?.assistant.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let inReply = MemoryManagerPromise.quoted(quote, in: interpretation.quoteText(reply))
            let inIncoming = !interpretation.appAuthored
                && MemoryManagerPromise.quoted(quote, in: interpretation.quoteText(turn?.asked ?? ""))
            if turn?.isCareWake == true || turn?.settlesOnly == true || (!inReply && !inIncoming) {
                appraisal.feeling = nil
            }
        }
        let mind = await substrate.foldTurn(
            context, record: record, incoming: turn?.asked, appraisal: appraisal,
            caring: interpretation.caring, cares: interpretation.cares,
            appAuthored: interpretation.appAuthored, seq: seq, momentID: momentID)
        await caresSourceChanged()
        var reaction: SomaticSignal?
        if !mind.reaction.isEmpty {
            var enriched = mind.event
            enriched.metadata.merge(mind.reaction) { _, new in new }
            reaction = CognitiveSomaticSignals.signal(from: enriched, id: UUID())
        }
        // A mind fold that did not save (an appraisal failed) folds no body either: the retry folds both, so the body never lives half a turn.
        guard mind.saved else { return false }
        let bodySaved = await foldBody(OrganismTurnFold(
            seq: seq, epoch: context.bodyEpoch, caring: mind.caring, caringWindow: mind.caringWindow,
            caringWhy: mind.caringWhy, reaction: reaction,
            correctionConfidence: reaction != nil && mind.event.sourceClass == .userStated ? 0.03 : 0))
        guard bodySaved else { return false }
        row.input?.folded = seq
        do {
            try await cognitiveStore.saveMoment(row)
            return true
        } catch {
            await noteMomentReadFailed(momentID, why: "completed fold not saved: \(error)")
            return false
        }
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

    /// Recover interrupted sequenced folds before newer admission so later stamps cannot overtake unfinished pieces.
    /// Skip pieces already at the sequence; the interpretation owner drains facts and lived settlement after opening.
    func refoldCutMoments() async {
        guard dataRoot.standardizedFileURL == PersistenceCore.defaultDataRoot().standardizedFileURL,
              let life = try? DataRootLife.current(in: dataRoot) else { return }
        guard let rows = await readMoments(states: [.meant]) else { return }
        for row in rows where row.life == life && row.kind == "turn" && row.foldSeq != nil {
            guard let record = row.input?.deferred,
                  let meaning = row.meaning.flatMap(AdaptiveMemoryPromoter.decodedMeaning) else { continue }
            do {
                let context = try await substrate.afterTurnContext(record: record,
                    careWakes: row.input?.turn?.isCareWake == true ? row.input?.turn?.careWakes ?? [] : [])
                _ = await foldInsideDoor(context, interpretation: meaning, momentID: row.id)
                RepairOwed.settle(dataRoot, operation: "cognition.moment.context:" + row.id, evidence: .init(source: "lived_moments", id: row.id))
            } catch {
                RepairOwed.owe(dataRoot, id: "moment-context:" + row.id, kind: .run,
                    operation: "cognition.moment.context:" + row.id, owner: "memory/embedding",
                    words: "This recorded moment's care context remains unavailable: \(error.localizedDescription)",
                    tap: "Repair the embedding owner in Settings → Memory. Its completed shares will not be repeated.")
            }
        }
    }
}
