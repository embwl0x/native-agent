import Foundation
import DeskCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `MindStream+ReturnProgress.swift` | Recover verified actions and dated observations for the same interrupted personal Desk return without settling the answer |

extension MindStream {
    func returnProgress(_ batch: Attention.Batch, returned: [Happening], available: ReturnRead) async throws -> String {
        guard !returned.isEmpty, returned.allSatisfy({
            $0.kind == .moment && $0.who == "self" && $0.subject.hasPrefix("queue:")
                && $0.route == batch.route && $0.peers == nil && $0.elevated == nil
        }) else { return "" }
        let earlier = available.batches.reversed().lazy.filter { prior, end in
            end?.status == .stopped && prior.deliveryID != batch.deliveryID && prior.members == batch.members
                && prior.route == batch.route && prior.digest == batch.digest
                && end?.evidence == Experience.Ref(source: "codex-completion-lifecycle", id: prior.deliveryID)
        }
        var progress = ReturnProgress(subject: returned.count == 1 ? returned.first?.subject : nil)
        for (index, pair) in earlier.enumerated() {
            if index == 3 { progress.incomplete = true; break }
            try Task.checkCancellation()
            do {
                try await progress.include(pair.batch, dataRoot: dataRoot)
            } catch is CancellationError { throw CancellationError() }
            catch {
                progress.incomplete = true
                nativeLog("MindStream: interrupted return evidence is incomplete: %@", error.localizedDescription)
            }
        }
        return progress.words
    }

    private struct ReturnProgress {
        let subject: String?
        var interrupted = false
        var incomplete = false
        var changes: [String] = []
        var reads: [String: Date] = [:]

        mutating func include(_ batch: Attention.Batch, dataRoot: URL) async throws {
            let store = ExperienceStore.at(dataRoot), run = CausalTransitionEvidence.opaqueIdentity(batch.deliveryID)
            guard let answer = try await store.experience(Experience.answer(run: run)), answer.kind == .answer,
                  answer.steeredBy == [], answer.addressedTo == ["conversation:" + batch.route],
                  answer.cause.count == 1, let turn = answer.cause.first,
                  let heard = try await store.experience(turn), heard.kind == .heard, heard.steeredBy == [],
                  heard.owes["answer"]?.to == "conversation:" + batch.route,
                  heard.evidence.contains(.init(source: "run", id: run)),
                  heard.outcome?.status == "interrupted" else { return }
            let read = try await TurnTracePersistLane(dataRootOverride: dataRoot).events(.init(subjects: [turn],
                kinds: Array(TurnTraceEvent.terminalKinds) + ["turn.accepted", "tool.dispatch", "tool.dispatch.closed"], limit: 257))
            let terminals = read.events.filter { TurnTraceEvent.isTerminalKind($0.kind) }
            guard !terminals.contains(where: { $0.kind == "turn.cancelled" || $0.terminalState == .stopped }) else { return }
            interrupted = true
            guard read.isClean, read.events.count <= 256, terminals.count == 1,
                  let terminal = terminals.first, terminal.kind == "turn.terminal", terminal.terminalState == .interrupted,
                  terminal.sessionId == batch.route,
                  read.events.contains(where: { $0.kind == "turn.accepted" && $0.sessionId == batch.route }),
                  let ordered = TurnTracePersistLane.coveredDispatches(read.events) else { incomplete = true; return }
            typealias Deed = TurnTracePersistLane.Deed
            var wrappers = Set<Deed.Key>(), changed = Set<Deed.Key>(), opened: [Deed.Key: Deed] = [:]
            for (_, event) in ordered {
                guard let fields = event.payload.objectValue, fields["automaticOrigin"] == nil else { continue }
                guard event.sessionId == batch.route, let deed = Deed(turn: turn, fields: fields) else { incomplete = true; continue }
                guard deed.included(in: wrappers) else { continue }
                if fields["phase"] == .string("begin") {
                    if deed.wrapper { wrappers.insert(deed.key) }
                    if opened.updateValue(deed, forKey: deed.key) != nil { incomplete = true }
                    continue
                }
                guard fields["phase"] == .string("end"), let start = opened.removeValue(forKey: deed.key),
                      start.action == deed.action, start.parent == deed.parent, start.wrapper == deed.wrapper,
                      let receipt = fields["receipt"]?.objectValue, let result = receipt["resultReceipt"]?.objectValue,
                      let id = receipt["id"]?.stringValue, UUID(uuidString: id) != nil else { incomplete = true; continue }
                if result["execution"] == .string("held") || result["execution"] == .string("not_run") || receipt["preview"] == .bool(true) { continue }
                let action = TurnEngine.lifeLine(deed.action)
                if result["effects"] == .string("none") || result["effects"] == nil && result["read_only"] == .bool(true) {
                    if deed.succeeded, result["read_only"] == .bool(true) { reads[action] = max(reads[action] ?? event.ts, event.ts) }
                    continue
                }
                guard deed.succeeded, result["effects"] == .string("occurred") else { incomplete = true; continue }
                if deed.wrapper {
                    if !changed.contains(deed.key) { incomplete = true }
                    continue
                }
                guard let act = try await store.experience(id), act.kind == .act, act.steeredBy == [], act.cause.contains(turn),
                      act.evidence.contains(.init(source: "detail", id: id)),
                      act.outcome?.domain == deed.action, act.outcome?.status == "ok", act.outcome?.effects == .occurred else {
                    incomplete = true
                    continue
                }
                if let parent = deed.parent { changed.insert(parent) }
                let here = act.claims.contains { claim in
                    claim.claim == "changed" && claim.evidence.contains { $0.source == "handle" && "queue:" + $0.id == subject }
                }
                changes.append(action + (here ? " on this item" : "") + " (receipt " + id + ")")
            }
            if !opened.isEmpty { incomplete = true }
        }

        var words: String {
            guard interrupted else { return "" }
            var lines = ["This occurrence was interrupted. The answer is still owed."]
            if !changes.isEmpty { lines.append("Changes already recorded: " + changes.prefix(4).joined(separator: ", ") + ". Do not repeat them.") }
            if !reads.isEmpty {
                let prior = reads.keys.sorted().prefix(5).compactMap { key in reads[key].map { key + " " + MyQueue.shown($0) } }
                lines.append("Earlier reads, subject to change: " + prior.joined(separator: ", ") + ".")
            }
            if incomplete || changes.count > 4 { lines.append("Some effects are unverified here. Reconcile before acting.") }
            return "\n[" + lines.joined(separator: " ") + "]"
        }
    }
}
