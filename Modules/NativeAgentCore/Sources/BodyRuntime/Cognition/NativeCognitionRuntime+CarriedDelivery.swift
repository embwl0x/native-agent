import Foundation
import NativeAgentShared
import MacNerves
import MindCore
import SenseCore
import NativeAgentCore
import DeskCore
import PersistenceCore
import ProviderRouting
// Blueprint: | `NativeCognitionRuntime+CarriedDelivery.swift` | Run habits, deliver fixed words and reconcile their settlements |

extension NativeCognitionRuntime {
    func runHabit(_ entry: MyQueue.Entry, once: String, at: Date, admission: MomentAdmission) async {
        let root = dataRoot, handle = entry.item.handle, carried = Self.carriedOnce(once)
        let store = SwiftNativeDeskStore(dataRoot: root)
        do {
            let receipt: JSONValue
            let ranNow: Bool
            if let run = try await MyQueueCarried.run(once: once, dataRoot: root) {
                if run.done == true {
                    let stillOwed = try await MyQueueCarried.owedSettlements(dataRoot: root).contains { $0.fingerprint == carried }
                    if !stillOwed {
                        await settle { _ = await self.settleQueueRepair(operation: "habit", owner: carried, id: carried) }
                    }
                    return
                }
                // A run kept before its effects is never repeated: it continues from what it returned, or goes to the agent if it never returned.
                guard let saved = run.habitReceipt else {
                    throw PersistenceCoreError.ioFailure("The saved habit run has no receipt: " + once)
                }
                receipt = saved
                ranNow = false
            } else {
                guard await admits(admission) else { return }
                let engine = try rootEngine()
                let reserved = JSONValue.object(["status": .string("outcome_unknown"),
                    "detail": .string("This habit's attempt was interrupted. Reconcile its effects before repeating it."),
                    "call": entry.step.action ?? .null])
                try await MyQueueCarried.keep(entry.item, once: once, receipt: reserved, store: store)
                guard await admits(admission) else {
                    // No call began. Withdraw only this exact reservation, so a fresh pass may admit unchanged work.
                    let withdrawn: Result<Void, Error> = await settle {
                        do { try await MyQueueCarried.withdrawUnstarted(once: once, receipt: reserved, dataRoot: root); return .success(()) }
                        catch { return .failure(error) }
                    }
                    try withdrawn.get()
                    return
                }
                receipt = await EnginePartWake.runCarried(entry.step, handle: handle, engine: engine)
                ranNow = true
            }
            let reply = ToolResult(receipt)
            let outcome = reply.payload.objectValue?["result"] ?? reply.payload
            let result = outcome.objectValue?["returned"] ?? outcome
            let returnedReply = ToolResult(result)
            let resultNamesOutcome = result.objectValue.map { fields in
                ["status", "state", "ok", "success", "error", "isError", "is_error"].contains { fields[$0] != nil }
            } ?? false
            let finished = reply.outcome == .succeeded
                && !Self.hasUnknownHabitEffects(reply.payload)
                && (!resultNamesOutcome || returnedReply.outcome == .succeeded)
                && !ChatToolOutcome.isWaitingApproval(reply.payload) && !reply.isWaitingInteraction
                && !ChatToolOutcome.isWaitingApproval(returnedReply.payload) && !returnedReply.isWaitingInteraction
                && result.objectValue?["needs_me"] == nil && outcome.objectValue?["needs_me"] == nil
                && receipt.objectValue?["needs_me"] == nil
                && outcome.objectValue?["handed_back"] == nil
                && outcome.objectValue?["accounting_error"] == nil
                && (result.objectValue?["again"] == nil || result.objectValue?["again"] == .null)
            // A completed call cannot decide its own worded end condition.
            let judgedEnd: Bool = { if case .words = MyQueue.until(entry) { return true }; return false }()
            let ran = reply.payload.objectValue?["receipts"]?.arrayValue?.compactMap(\.objectValue) ?? [reply.payload.objectValue ?? [:]]
            let looked = !ran.isEmpty && ran.allSatisfy {
                $0["read_only"] == .bool(true) && $0["action"]?.stringValue?.hasPrefix("authored.") != true
            }
            // Fixed words from other origins need judgment even when the action finished.
            let hasWords = entry.step.say.map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false
            let words = MyQueue.spoken(entry)
            let completed = finished && !judgedEnd && !looked && (!hasWords || words != nil)
            let note: String? = if completed { try Self.habitNote(returnedReply.payload, at: at) } else { nil }
            let noteAwaitingSpeech = words == nil ? nil : note
            let pending: MyQueueCarried.Settlement?
            if ranNow || noteAwaitingSpeech != nil {
                let saved: Result<MyQueueCarried.Settlement?, Error> = await settle {
                    do {
                        return .success(try await MyQueueCarried.keep(entry.item, once: once, receipt: receipt,
                            noteAwaitingSpeech: noteAwaitingSpeech, store: store))
                    } catch { return .failure(error) }
                }
                pending = try saved.get()
            } else {
                pending = nil
            }
            guard completed else {
                let handedOff = await post(entry.item, once: once, at: at, receipt: reply.payload, admission: admission)
                if handedOff, reply.payload.objectValue?["status"] != .string("outcome_unknown"),
                   !Self.hasUnknownHabitEffects(reply.payload) {
                    await settle { _ = await self.settleQueueRepair(operation: "habit", owner: carried, id: carried) }
                }
                return
            }
            if let words {
                var delivered = false
                // Speaking is new work; only the still-current step can admit it.
                if !isAdmissionClosed, !Task.isCancelled,
                   let current = try await MyQueue.entry(handle, store: store), current.step == entry.step {
                    delivered = await deliverSay(current, words: words, once: once, at: at,
                        habitNote: pending?.notes.first ?? note, admission: admission)
                }
                if let pending {
                    let unsaved: (any Error)? = await settle {
                        do { try await MyQueueCarried.finish(pending, store: store); return nil }
                        catch { return error }
                    }
                    if let unsaved { throw unsaved }
                }
                if delivered {
                    await settle { _ = await self.settleQueueRepair(operation: "habit", owner: carried, id: carried) }
                }
            } else {
                let settled = await settle { await self.settleCarriedDelivery(entry, once: once, words: nil, habitNote: note, at: at) }
                if settled {
                    await settle { _ = await self.settleQueueRepair(operation: "habit", owner: carried, id: carried) }
                }
            }
        } catch is CancellationError {
            return
        } catch {
            owe("habit", carried, "Its habit needs reconciliation: " + error.localizedDescription)
        }
    }

    /// Outer success cannot confirm uncertain inner effects.
    private static func hasUnknownHabitEffects(_ value: JSONValue) -> Bool {
        switch value {
        case .object(let fields):
            let reply = ToolResult(value)
            return reply.effects == .unknown || fields.values.contains(where: hasUnknownHabitEffects)
        case .array(let values): return values.contains(where: hasUnknownHabitEffects)
        default: return false
        }
    }

    private static let knockLine = "Left you something in chat. No reply needed."

    /// Fixed words land in the current conversation between turns. Speech is keyed by the moment, so an uncertain delivery is reconciled at its original
    /// destination before any repeat; words that could not be said stay due and are tried again at the next read, never turned into a thought.
    @discardableResult
    func deliverSay(_ entry: MyQueue.Entry, words: String, once: String, at: Date, habitNote: String? = nil,
                            admission: MomentAdmission) async -> Bool {
        let root = dataRoot, handle = entry.item.handle
        let key = SwiftNativeChatOrchestrationClient.proactiveSpeechIdempotencyKey(scope: "intention.say:" + handle, content: once)
        guard let anchor = ConversationAnchor.currentSessionId(dataRoot: root) else {
            nativeLog("intention say: no current conversation for %@", handle)
            return false
        }
        do {
            if habitNote == nil, try await MyQueueCarried.run(once: once, dataRoot: root)?.done == true {
                await post(entry.item, once: once, at: at, admission: admission)
                return false
            }
            // Stamp the destination conversation's route rather than the turn that released the intention.
            let route = try await HumanConversationReader.read(sessionID: anchor, dataRoot: root).route
            guard ChatTurnSteering.liveSessions(dataRoot: root).isEmpty, await admits(admission) else { return false }
            let engine = try rootEngine()
            let chat = engine.chatClient(tools: engine.toolDispatchClient(enforceAppAutonomy: false))
            let turn = Turn(dataRoot: root, session: anchor).with(\.envelope, route)
            let outcome = try await chat.speakProactively(content: words, caller: .reachOut,
                idempotencyKey: key, sessionId: anchor, turn: turn)
            switch outcome {
            case .posted(let session, _):
                if !Task.isCancelled, !isAdmissionClosed {
                    do {
                        let attention = engine.ports.backgroundWork.attention
                        guard attention.dataRoot.standardizedFileURL == root.standardizedFileURL else {
                            throw PersistenceCoreError.ioFailure("Notification delivery is unavailable for this data root.")
                        }
                        try await attention.tell(Matter(id: key, form: .words, from: "intention",
                            title: PersonaCompiler.agentDisplayName(dataRoot: root), summary: Self.knockLine, open: "chat:" + session),
                            reach: .person(from: nil), at: at, turn: turn)
                    } catch { await knockFailed(error, eventID: key) }
                }
            case .duplicate:
                // A duplicate proves the append committed; finish any interrupted Desk settlement.
                break
            }
            return await settle { await self.settleCarriedDelivery(entry, once: once, words: words, habitNote: habitNote, at: at) }
        } catch {
            nativeLog("intention say: %@ stays due: %@", handle, error.localizedDescription)
            return false
        }
    }

    private func knockFailed(_ error: Error, eventID: String) async {
        RepairOwed.owe(dataRoot, id: "notification:" + eventID, kind: .run,
            operation: "cognition.notification:" + eventID, owner: "AttentionRouter",
            words: "The words were posted, but their notification is unavailable: " + error.localizedDescription,
            tap: "Repair notification delivery in Settings → Doctor. Do not post the words again.")
        await substrate.recordReceipt(kind: "notification.unavailable", payload: .object([
            "eventId": .string(eventID), "speech": .string("posted"),
            "error": .string(error.localizedDescription),
        ]))
    }

    private static func habitNote(_ result: JSONValue, at: Date) throws -> String {
        let clock = DateFormatter(); clock.locale = Locale(identifier: "en_US_POSIX"); clock.dateFormat = "h:mm a"
        let fields = result.objectValue
        let summary = try fields?["summary"]?.stringValue ?? fields?["detail"]?.stringValue
            ?? fields?["confirmation"]?.stringValue ?? result.serialize(pretty: false)
        return "Ran \(clock.string(from: at)): " + String(summary.split(whereSeparator: \.isNewline).joined(separator: " ").prefix(500))
    }

    @discardableResult
    private func settleCarriedDelivery(_ entry: MyQueue.Entry, once: String, words: String?, habitNote: String?, at: Date) async -> Bool {
        let carried = Self.carriedOnce(once)
        do {
            var notes = [habitNote].compactMap { $0 }
            if let words {
                notes.append("Said \(MyQueue.shown(at)): \"\(words)\"")
            }
            // Spend the moment and record its Desk debt in one write; recovery closes only the unchanged once-step.
            let store = SwiftNativeDeskStore(dataRoot: dataRoot)
            let debt = try await MyQueueCarried.delivered(entry.item, once: once, notes: notes,
                reason: habitNote == nil ? "said" : "habit finished", store: store)
            let finished = try await MyQueueCarried.finish(debt, store: store, keepProof: true)
            let proved: Bool
            if finished {
                proved = true
            } else {
                proved = try await MyQueueCarried.isFinished(debt.id, dataRoot: dataRoot)
            }
            guard proved else { return false }
            await settleAndClearFinished(debt)
            return true
        } catch {
            owe("settlement", carried, "Its delivery finished but its Desk settlement remains owed: " + error.localizedDescription)
            return false
        }
    }

    func finishOwedCarriedSettlements() async {
        await settle {
            do {
                let store = SwiftNativeDeskStore(dataRoot: self.dataRoot)
                for debt in try await MyQueueCarried.owedSettlements(dataRoot: store.dataRoot) {
                    do { _ = try await MyQueueCarried.finish(debt, store: store, keepProof: true) }
                    catch { nativeLog("intention settlement: %@ remains owed: %@", debt.id, error.localizedDescription) }
                }
                for debt in try await MyQueueCarried.finishedSettlements(dataRoot: store.dataRoot) {
                    await self.settleAndClearFinished(debt)
                }
            } catch { nativeLog("intention settlements unreadable: %@", error.localizedDescription) }
        }
    }

    private func settleAndClearFinished(_ debt: MyQueueCarried.Settlement) async {
        guard await settleQueueRepair(operation: "settlement", owner: debt.fingerprint, id: debt.id) else { return }
        if debt.reason == "habit finished" {
            guard await settleQueueRepair(operation: "habit", owner: debt.fingerprint, id: debt.id) else { return }
        }
        do {
            try await MyQueueCarried.clearFinished(debt.id, dataRoot: dataRoot)
        } catch {
            nativeLog("MY QUEUE settlement %@ proof clear unavailable: %@", debt.id, error.localizedDescription)
        }
    }

    @discardableResult
    func settleQueueRepair(operation: String, owner: String, id: String) async -> Bool {
        do {
            try await RepairOwed.settleChecked(
                dataRoot,
                operation: "queue." + operation,
                owner: owner,
                evidence: .init(source: "queue", id: id)
            )
            return true
        } catch {
            nativeLog("MY QUEUE %@ %@ repair settlement unavailable: %@", operation, owner, error.localizedDescription)
            return false
        }
    }

    func owe(_ operation: String, _ subject: String, _ words: String) {
        nativeLog("MY QUEUE %@ %@: %@", operation, subject, words)
        queueFailures += 1
        queueUnsettled.insert(operation)
        RepairOwed.owe(dataRoot, id: "queue." + operation + ":" + subject, kind: .run, operation: "queue." + operation, owner: subject,
            words: subject + ": " + words, tap: "Repair the named storage, preserving its records; the Desk's next read takes the step again.")
    }

    func mended(_ operations: [String]) {
        for operation in operations where queueUnsettled.remove(operation) != nil {
            RepairOwed.settle(dataRoot, operation: "queue." + operation, evidence: .init(source: "queue", id: operation))
        }
    }
}
