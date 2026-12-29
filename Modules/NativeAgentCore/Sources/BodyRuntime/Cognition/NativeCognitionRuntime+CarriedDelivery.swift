import Foundation
import NativeAgentShared
import MacNerves
import MindCore
import SenseCore
import NativeAgentCore
import DeskCore
import PersistenceCore
import ProviderRouting
// Blueprint: | `NativeCognitionRuntime+CarriedDelivery.swift` | Run habits, settle quiet readings, carry changes as news or judgment, and deliver fixed words |

extension NativeCognitionRuntime {
    func runHabit(_ entry: MyQueue.Entry, once: String, at: Date, admission: MomentAdmission) async -> Bool {
        let root = dataRoot, handle = entry.item.handle, carried = Self.carriedOnce(once)
        let store = DeskStore(dataRoot: root)
        do {
            let receipt: JSONValue
            let ranNow: Bool
            let reading: WatchReading?
            let previous = try await MyQueueCarried.run(once: once, dataRoot: root, includingPreviousFor: handle)
            if let run = previous, run.once == once {
                if run.done == true {
                    if entry.step.watch != nil { try await MyQueue.consumeRelease(entry.item, once: once, store: store) }
                    return true
                }
                guard let saved = run.habitReceipt else {
                    throw PersistenceCoreError.ioFailure("The saved habit run has no receipt: " + once)
                }
                receipt = saved
                reading = nil
                ranNow = false
            } else {
                if let previous, previous.done != true,
                   previous.watch == nil || previous.watch?.stamp == MyQueueReady.stamp(entry.item) {
                    guard let attempt = previous.once, let started = MyQueueCarried.occurrenceDate(attempt),
                          let saved = previous.habitReceipt else {
                        throw PersistenceCoreError.ioFailure("The prior attempt needs its original receipt.")
                    }
                    let recorded = try await ExperienceStore.at(root).experience(Happening.id(once: attempt))
                    if recorded == nil {
                        let review = ToolResult(saved)
                        guard await post(entry.item, once: attempt, at: started, receipt: (review, Self.hasUnknownHabitEffects(saved)),
                                         admission: admission) else { return false }
                    }
                }
                guard await admits(admission) else { return false }
                let engine = try rootEngine()
                let reserved = entry.step.watch == nil
                    ? JSONValue.object(["status": .string("outcome_unknown"),
                        "detail": .string("This habit's attempt was interrupted. Reconcile its effects before repeating it."),
                        "call": entry.step.action ?? .null])
                    : JSONValue.object(["status": .string("outcome_unknown"), "detail": .string("My watch was interrupted before I could save its answer.")])
                try await MyQueueCarried.keep(entry.item, once: once, receipt: reserved,
                    watch: entry.step.watch == nil ? nil : previous?.watch, store: store)
                guard await admits(admission) else {
                    try await settle { try await MyQueueCarried.withdrawUnstarted(once: once, receipt: reserved, previous: previous, dataRoot: root) }
                    return false
                }
                if let names = entry.step.watch {
                    let result = await WatchReading.observe(names, entry: entry, previous: previous, at: admission.moment.occurrence, engine: engine)
                    reading = result
                    receipt = result.receipt
                } else {
                    reading = nil
                    receipt = await PartWakeCoordinator.runCarried(entry, engine: engine)
                }
                ranNow = true
            }
            let attempt = HabitResult(receipt)
            let reply = attempt.reply, returnedReply = attempt.returnedReply
            let finished = attempt.finished, unknownEffects = attempt.unknownEffects
            let watching = entry.step.watch != nil
            let quiet = reading?.quiet == true
            let observed = reading == nil ? previous?.watch : reading?.observation
            let judgedEnd = entry.step.aim != nil
            let ran = reply.payload.objectValue?["receipts"]?.arrayValue?.compactMap(\.objectValue) ?? [reply.payload.objectValue ?? [:]]
            let looked = !ran.isEmpty && ran.allSatisfy {
                ActDid(in: $0) == .looked && $0["action"]?.stringValue?.hasPrefix("authored.") != true
            }
            let hasWords = entry.step.say.map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false
            let words = entry.step.question == nil || receipt.objectValue?["answer"] == .string("yes") ? MyQueue.spoken(entry) : nil
            let news = entry.step.keepsNews
            let completed = finished && !judgedEnd && (watching
                ? !quiet && reply.said("completed") && reply.outcome == .succeeded && (words != nil || news)
                : !looked && (!hasWords || words != nil))
            let note: String? = if completed { try Self.habitNote(watching ? receipt : returnedReply.payload, at: at) } else { nil }
            let noteAwaitingSpeech = words == nil ? nil : note
            let pending: MyQueueCarried.Settlement?
            if ranNow || noteAwaitingSpeech != nil {
                pending = try await settle {
                    try await MyQueueCarried.keep(entry.item, once: once, receipt: receipt,
                        noteAwaitingSpeech: noteAwaitingSpeech, watch: watching ? observed : nil, quiet: quiet, store: store)
                }
            } else {
                pending = nil
            }
            if watching {
                guard let current = try await MyQueue.entry(handle, store: store), current.step.sameFiling(as: entry.step),
                      current.step.canRun, !current.item.isStopped, !MyQueue.isOver(current, at: now()) else { return false }
                if quiet {
                    try await settle { try await MyQueue.consumeRelease(entry.item, once: once, store: store) }
                    return true
                }
            }
            guard completed else {
                return await post(entry.item, once: once, at: at, receipt: (reply, unknownEffects), admission: admission)
            }
            if news {
                let fields = receipt.objectValue ?? [:]
                guard let summary = WatchReading.summary(receipt) else {
                    throw PersistenceCoreError.ioFailure("The watch kept no change to report.")
                }
                let evidence = fields["dispatch_receipt_id"]?.stringValue.map { " · receipt " + $0 } ?? ""
                let change = SenseNews(senseID: "watch", version: 1, address: entry.name + evidence,
                    summary: summary, at: at, observationID: handle, changeID: once,
                    peers: entry.step.peers, elevated: entry.step.elevated, whose: WhoseWords.recorded(in: receipt))
                guard await SenseNewsBoard.shared.keep(change) else {
                    throw PersistenceCoreError.ioFailure("I couldn't save the change for my next turn.")
                }
            }
            if let words {
                var delivered = false
                if !isAdmissionClosed, !Task.isCancelled,
                   let current = try await MyQueue.entry(handle, store: store), current.step.sameFiling(as: entry.step) {
                    delivered = await deliverSay(current, words: words, once: once, at: at,
                        habitNote: pending?.notes.first ?? note, admission: admission)
                }
                if let pending {
                    _ = try await settle { try await MyQueueCarried.finish(pending, store: store) }
                }
                return delivered
            } else {
                return await settle { await self.settleCarriedDelivery(entry, once: once, words: nil, habitNote: note, at: at) }
            }
        } catch is CancellationError {
            return false
        } catch {
            queueFailed("habit", carried, "Its habit needs reconciliation: " + error.localizedDescription)
            return false
        }
    }

    struct HabitResult {
        let reply: ToolResult
        let returnedReply: ToolResult
        let answered: Bool
        let finished: Bool
        let unknownEffects: Bool

        init(_ receipt: JSONValue) {
            let reply = ToolResult(receipt)
            let outcome = reply.payload.objectValue?["result"] ?? reply.payload
            let result = outcome.objectValue?["returned"] ?? outcome
            let returnedReply = ToolResult(result)
            let resultNamesOutcome = result.objectValue.map { fields in
                ["status", "state", "ok", "success", "error", "isError", "is_error"].contains { fields[$0] != nil }
            } ?? false
            let unknownEffects = NativeCognitionRuntime.hasUnknownHabitEffects(reply.payload)
            let answered = !unknownEffects
                && !ChatToolOutcome.isWaitingApproval(reply.payload) && !reply.isWaitingInteraction
                && !ChatToolOutcome.isWaitingApproval(returnedReply.payload) && !returnedReply.isWaitingInteraction
                && result.objectValue?["needs_me"] == nil && outcome.objectValue?["needs_me"] == nil
                && receipt.objectValue?["needs_me"] == nil
                && outcome.objectValue?["handed_back"] == nil
                && outcome.objectValue?["accounting_error"] == nil
                && (result.objectValue?["again"] == nil || result.objectValue?["again"] == .null)
            self.reply = reply
            self.returnedReply = returnedReply
            self.unknownEffects = unknownEffects
            self.answered = answered
            finished = answered && reply.outcome == .succeeded
                && (!resultNamesOutcome || returnedReply.outcome == .succeeded)
        }
    }

    private static func hasUnknownHabitEffects(_ value: JSONValue) -> Bool {
        switch value {
        case .object(let fields):
            let reply = ToolResult(value)
            return reply.effects == .unknown || fields.values.contains(where: hasUnknownHabitEffects)
        case .array(let values): return values.contains(where: hasUnknownHabitEffects)
        default: return false
        }
    }

    private static func knockKind(_ entry: MyQueue.Entry, ran: Bool, at: Date) -> String {
        (ran ? "What I ran at " : entry.step.requestedWords ? "Your reminder, " : "A note from me, ") + at.formatted(date: .omitted, time: .shortened)
    }

    @discardableResult
    func deliverSay(_ entry: MyQueue.Entry, words: String, once: String, at: Date, habitNote: String? = nil,
                            admission: MomentAdmission) async -> Bool {
        let root = dataRoot, handle = entry.item.handle
        let delivery = habitNote == nil ? MyQueueReady.delivery(entry, words: words, occurrence: once) : once
        let key = TurnRunner.proactiveSpeechIdempotencyKey(scope: "intention.say:" + handle, content: delivery)
        do {
            var spent = habitNote == nil && delivery != once && MyQueue.spokeUnderOccurrence(entry, words: words)
            if habitNote == nil, !spent { spent = try await MyQueueCarried.run(once: delivery, dataRoot: root)?.done == true }
            if spent {
                return await post(entry.item, once: once, at: at, speechSpent: true, admission: admission)
            }
            let notice = try Unasked.notice(at: root, requested: entry.step.requestedWords)
            let existing = try await ForPerson.at(root).matter(key)
            if MyQueueReady.isReminder(entry.item) {
                guard existing != nil else { return false }
                return await settle {
                    await self.settleCarriedDelivery(entry, once: delivery, words: words, habitNote: nil, at: at)
                }
            }
            if !notice.speaks || existing?.notice?.speaks == false {
                guard await admits(admission) else { return false }
                let note = Matter(id: key, form: .words, from: "intention", title: PersonaCompiler.agentDisplayName(dataRoot: root),
                                  subtitle: Self.knockKind(entry, ran: habitNote != nil, at: at), summary: words)
                if existing == nil {
                    try await ForPerson.at(root).tell(note, doors: Door.person(thread: nil), steeredBy: entry.step.peers, decided: notice)
                }
                return await settle {
                    await self.settleCarriedDelivery(entry, once: delivery, words: words, habitNote: habitNote, at: at, inbox: true)
                }
            }
            guard let anchor = ConversationAnchor.currentSessionId(dataRoot: root) else {
                nativeLog("intention say: no current conversation for %@", handle)
                return false
            }
            let route = try await HumanConversationReader.read(sessionID: anchor, dataRoot: root).route
            guard ChatTurnSteering.liveSessions(dataRoot: root).isEmpty, await admits(admission) else { return false }
            let engine = try rootEngine()
            let chat = engine.chatClient(tools: engine.toolDispatchClient(enforceAppAutonomy: false))
            var turn = Turn(dataRoot: root, session: anchor).with(\.envelope, route)
            turn.ownWork = entry.item.isOwnWork
            turn.peerSteering = PeerDataTaint(dataRoot: root, restoring: entry.step.peers, elevated: entry.step.elevated)
            let outcome = try await chat.speakProactively(content: words, caller: .reachOut,
                idempotencyKey: key, sessionId: anchor, turn: turn)
            let (session, run) = switch outcome {
            case .posted(let session, let run, _), .duplicate(let session, let run, _): (session, run)
            }
            let knock = Matter(id: key, form: .words, from: "intention", title: PersonaCompiler.agentDisplayName(dataRoot: root),
                               subtitle: Self.knockKind(entry, ran: habitNote != nil, at: at), summary: words,
                               open: "chat:" + session, evidence: [.init(source: "run", id: run)], requested: entry.step.requestedWords)
            let steeredBy = turn.steeringStamp()
            return await settle {
                do { try await ForPerson.at(root).tell(knock, doors: Door.person(thread: nil), steeredBy: steeredBy, decided: notice) }
                catch {
                    await self.knockFailed(error, eventID: key)
                    return false
                }
                return await self.settleCarriedDelivery(entry, once: delivery, words: words, habitNote: habitNote, at: at)
            }
        } catch {
            nativeLog("intention say: %@ stays due: %@", handle, error.localizedDescription)
            return false
        }
    }

    private func knockFailed(_ error: Error, eventID: String) async {
        nativeLog("intention say: the words of %@ were posted, but not their notification: %@", eventID, error.localizedDescription)
        await substrate.recordReceipt(kind: "notification.unavailable", payload: .object([
            "eventId": .string(eventID), "speech": .string("posted"),
            "error": .string(error.localizedDescription),
        ]))
    }

    private static func habitNote(_ result: JSONValue, at: Date) throws -> String {
        let clock = DateFormatter(); clock.locale = Locale(identifier: "en_US_POSIX"); clock.dateFormat = "h:mm a"
        let fields = result.objectValue
        let summary = try WatchReading.summary(result) ?? fields?["detail"]?.stringValue
            ?? fields?["confirmation"]?.stringValue ?? result.serialize(pretty: false)
        return "Ran \(clock.string(from: at)): " + String(summary.split(whereSeparator: \.isNewline).joined(separator: " ").prefix(500))
    }

    @discardableResult
    private func settleCarriedDelivery(_ entry: MyQueue.Entry, once: String, words: String?, habitNote: String?, at: Date, inbox: Bool = false) async -> Bool {
        let carried = Self.carriedOnce(once)
        do {
            var notes = [habitNote].compactMap { $0 }
            if let words {
                notes.append((inbox ? "Filed " : "Said ") + "\(MyQueue.shown(at)): \"\(words)\"")
            }
            let store = DeskStore(dataRoot: dataRoot)
            let debt = try await MyQueueCarried.delivered(entry.item, once: once, notes: notes,
                reason: inbox ? "filed" : habitNote == nil ? "said" : "habit finished", store: store)
            let finished = try await MyQueueCarried.finish(debt, store: store, keepProof: true)
            let proved: Bool
            if finished {
                proved = true
            } else {
                proved = try await MyQueueCarried.isFinished(debt.id, dataRoot: dataRoot)
            }
            guard proved else { return false }
            await clearFinished(debt)
            return true
        } catch {
            queueFailed("settlement", carried, "Its delivery finished but its Desk settlement remains owed: " + error.localizedDescription)
            return false
        }
    }

    func finishOwedCarriedSettlements() async {
        await settle {
            do {
                let store = DeskStore(dataRoot: self.dataRoot)
                for debt in try await MyQueueCarried.owedSettlements(dataRoot: store.dataRoot) {
                    do { _ = try await MyQueueCarried.finish(debt, store: store, keepProof: true) }
                    catch { nativeLog("intention settlement: %@ remains owed: %@", debt.id, error.localizedDescription) }
                }
                for debt in try await MyQueueCarried.finishedSettlements(dataRoot: store.dataRoot) {
                    await self.clearFinished(debt)
                }
            } catch { nativeLog("intention settlements unreadable: %@", error.localizedDescription) }
        }
    }

    private func clearFinished(_ debt: MyQueueCarried.Settlement) async {
        do {
            try await MyQueueCarried.clearFinished(debt.id, dataRoot: dataRoot)
        } catch {
            nativeLog("MY QUEUE settlement %@ proof clear unavailable: %@", debt.id, error.localizedDescription)
        }
    }

    func queueFailed(_ operation: String, _ subject: String, _ words: String) {
        nativeLog("MY QUEUE %@ %@: %@", operation, subject, words)
    }
}
