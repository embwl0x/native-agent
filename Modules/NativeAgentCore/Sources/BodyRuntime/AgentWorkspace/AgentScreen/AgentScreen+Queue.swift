import Foundation
import NativeAgentCore
import DeskCore
import MindCore
import PersistenceCore
import SenseCore
import NativeAgentShared
import MacNerves
// Blueprint: | `AgentScreen+Queue.swift` | Gather queue evidence and bind named workspace actions |

extension AgentScreen {
    private static func approvalCompleted(_ record: ApprovalRecord) -> Bool {
        guard record.decision == "approved", let result = record.executedAction?.objectValue else { return false }
        if record.action == ApprovalInbox.skillScriptInstallAction,
           result["status"] == nil, record.recordedExecutionResultClass == nil {
            return result["installed"] == .bool(true)
        }
        return record.executionResultClass == .succeeded
    }

    package static func queueContext(items: [DeskItem], dataRoot: URL, now: Date) async throws -> MyQueue.Context {
        let cardsNeedingReleaseEvidence = Set(items.compactMap(MyQueue.entry).compactMap(MyQueue.cardNeedingReleaseEvidence))
        var completed: Set<String> = []
        for id in cardsNeedingReleaseEvidence {
            if let card = try await queueCard(id, dataRoot: dataRoot), card.completed { completed.insert(id) }
        }
        let presence = PersonPresence.read(dataRoot: dataRoot, now: now).transition
        var context = MyQueue.Context(now: now, completedCards: completed,
                                     occurrence: { step, now in IntentionClock.occurrence(step, at: now) }, presence: { presence })
        let subjects = items.compactMap { item -> String? in
            guard MyQueue.carries(item) else { return nil }
            switch item.nextMove {
            case .agent, .event(.review), .event(.moment(.quiet)), .event(.moment(.at)): return "queue:" + item.handle
            default: return nil
            }
        }
        for item in items where item.isPursuit {
            if let decision = MyQueue.PursuitReturn(item, in: items), try decision.pending(dataRoot: dataRoot) {
                context.pursuitReturns[item.handle] = decision
            }
        }
        context.latestOccurrences = try await ExperienceStore.at(dataRoot).latestMomentOccurrences(subjects: subjects)
        return context
    }

    package struct QueueCard: Sendable {
        let decision: String?
        let completed: Bool

        static let waiting = Self(decision: nil, completed: false)
    }

    package static func queueApprovalSteering(_ record: ApprovalRecord) throws -> (sources: [String], elevated: [String]) {
        try PeerDataTaint.steer(in: record.payload.objectValue?["peer"])
    }

    package static func queueCard(_ card: String, dataRoot: URL) async throws -> QueueCard? {
        do {
            let approval = try await ApprovalInbox(root: dataRoot).get(card)
            guard approval.status == "resolved", let decision = approval.decision,
                  decision != "approved" || approval.executedAction != nil else {
                return .waiting
            }
            if approval.payload.objectValue?["kind"] == .string("chat_tool_approval") {
                _ = try queueApprovalSteering(approval)
                if ApprovalInbox.continuationIsPending(approval)
                    || ApprovalInbox.continuationClaimIsOpen(approval)
                    || ApprovalInbox.continuationOutcomeIsUnknown(approval) { return .waiting }
            }
            return QueueCard(decision: decision, completed: approvalCompleted(approval))
        } catch ApprovalInboxError.notFound {
            guard let matter = try await ExperienceStore.at(dataRoot).experience("interaction:" + card) else { return nil }
            guard let ref = matter.evidence.first(where: { $0.id == card && $0.source.hasPrefix(Matter.conversations) }),
                  let session = NativeAgentChatSessionID.normalizedPathComponent(String(ref.source.dropFirst(Matter.conversations.count))) else {
                throw PersistenceCoreError.ioFailure("Interaction \(card) has no originating conversation evidence.")
            }
            let path = dataRoot.appendingPathComponent(Matter.messages(session) + ".jsonl")
            let life = try DataRootLife.current(in: dataRoot)
            let rows = try await DurableFiles.readJSONL(path)
            guard let row = rows.first(where: {
                let metadata = $0.objectValue?["metadata"]?.objectValue
                return metadata?["kind"] == .string(InlineInteractionWire.transcriptKind)
                    && metadata?[InlineInteractionWire.metadataKey]?.objectValue?["id"] == .string(card)
            }), let saved = try InlineInteractionWire.checkedCard(in: row, lifeID: life) else {
                throw PersistenceCoreError.ioFailure("Interaction \(card) is missing from its originating conversation.")
            }
            if let state = saved.continuation?.state, [.waiting, .claimed, .replaying].contains(state) { return .waiting }
            switch saved.state {
            case .settled: return QueueCard(decision: "approved", completed: true)
            case .declined, .superseded: return QueueCard(decision: "declined", completed: false)
            default: return .waiting
            }
        }
    }

    package enum CardFollowUp: String, Sendable {
        case waiting, released, dropped, offered, changed, finishedHabit, settlementOwed
    }

    package static func reconcileFiledCard(_ entry: MyQueue.Entry, store: DeskStore) async throws -> CardFollowUp? {
        guard case .afterCard(let id)? = MyQueue.when(entry) else { return nil }
        return try await DurableFiles.withFileLock(store.opsPath) { () -> CardFollowUp in
            guard let current = try await MyQueue.entry(entry.item.handle, store: store),
                  MyQueue.when(current) == .afterCard(id), current.step.filedAt == entry.step.filedAt else { return .changed }
            if MyQueue.cardIsReleased(current, card: id) { return .released }
            guard let card = try await queueCard(id, dataRoot: store.dataRoot) else { throw ApprovalInboxError.notFound(id) }
            guard let decision = card.decision else { return .waiting }
            if try await store.runHold(current.item.handle) != nil { return .waiting }
            return try await settleCardStep(current, card: id, decision: decision, completed: card.completed,
                                            handOff: false, store: store)
        }
    }

    private static func droppedAfterCard(_ decision: String, dataRoot: URL) -> String {
        decision == "denied" ? "dropped by \(names(dataRoot).person)" : "dropped: the card was \(decision)"
    }

    private static func settleCardStep(_ entry: MyQueue.Entry, card: String, decision: String, completed: Bool, handOff: Bool,
                                       store: DeskStore) async throws -> CardFollowUp {
        if decision != "approved" {
            let ending = try await MyQueue.finish(entry, dropped: true, why: droppedAfterCard(decision, dataRoot: store.dataRoot), store: store)
            return ending == .finishedHabit ? .finishedHabit : .dropped
        }
        guard completed, entry.step.canRun else { return .waiting }
        if MyQueue.cardIsReleased(entry, card: card) { return .released }
        guard entry.peerBorn || entry.item.title == entry.step.title(dataRoot: store.dataRoot) else { return .changed }
        if handOff { return try await MyQueue.canOfferCardHandoff(entry, store: store) ? .offered : .settlementOwed }
        var released = entry.step
        released.status = .cardReleased(card)
        _ = try await MyQueue.update(entry, step: released, store: store)
        return .released
    }

    package static func resume(card: String, decision: String, completed: Bool, handOff: Bool,
                               fileAccessCeiling: ICloudChatFileAccessPolicy.Ceiling? = nil,
                               excluding handoff: [MyQueue.Entry] = [], dataRoot: URL) async
        -> (text: String, sources: [String], handoff: [MyQueue.Entry]) {
        let store = DeskStore(dataRoot: dataRoot)
        let state: DeskState
        do { state = try await store.liveState() }
        catch { return ("""
            Queued follow-up unavailable: \(error.localizedDescription). The card settled, but its queued work could not be read; repair Desk storage \
            before continuing it.
            """, [], []) }
        var lines: [String] = [], sources: [String] = []
        var offered: [MyQueue.Entry] = []
        let now = Date(), plan = DeskSequencing.compute(state, now: now)
        for entry in MyQueue.entries(state) where MyQueue.when(entry) == .afterCard(card) {
            guard !handoff.contains(where: { $0.item.handle == entry.item.handle && $0.item.updatedAt == entry.item.updatedAt }) else { continue }
            sources += entry.step.peers + entry.step.elevated
            let queued = "\(entry.name) \"\(entry.step.words)\""
            let habitCeiling = entry.step.action == nil ? nil : entry.step.fileAccessCeiling
            let ready = plan.byHandle[entry.item.handle]?.isReady == true
            let takesStep = handOff && ready && !MyQueue.isOver(entry, at: now)
                && (habitCeiling.map { $0.modes.isEmpty || fileAccessCeiling?.holds($0) == true } ?? true)
            do {
                switch try await settleCardStep(entry, card: card, decision: decision, completed: completed, handOff: takesStep, store: store) {
                case .dropped:
                    let why = droppedAfterCard(decision, dataRoot: dataRoot)
                    lines.append("The step you queued for after this card was \(why): \(queued).")
                case .waiting:
                    let cause: String
                    if !completed { cause = "The approved call did not confirm success" }
                    else if entry.step.statusIsUnreadable { cause = "The queued step's saved status is unreadable" }
                    else { cause = "The queued step is stopped" }
                    lines.append(cause + ", so the step was not run and is still in MY QUEUE: \(queued).")
                case .changed:
                    lines.append("You queued \(entry.name) for after this card as \"\(entry.step.words)\", but it reads "
                        + "\"\(entry.item.title)\" now. It was not run; look at it and decide.")
                case .offered:
                    offered.append(entry)
                    lines.append("Queued after this card (\(entry.name)): \"\(entry.step.words)\""
                        + (entry.step.actionText.map { "\nHabit: " + $0 } ?? ""))
                    lines.append("Do it now with your usual actions, in this turn.")
                case .released:
                    if handOff, !ready {
                        lines.append("The step you queued for after this card is released but held on the Desk; it comes back when what holds it clears: \(queued).")
                    }
                case .finishedHabit:
                    lines.append("The habit already finished and its queued step is now done: \(queued).")
                case .settlementOwed:
                    lines.append("The queued step has a carried settlement to finish in MY QUEUE: \(queued).")
                }
            } catch is MyQueue.Superseded {
                lines.append("The step you queued for after this card, \(queued), changed or closed before the card settled. The newer state was kept.")
            } catch {
                lines.append("Settlement needs repair for the step queued after this card, \(queued): " + error.localizedDescription + ".")
            }
        }
        return (lines.joined(separator: "\n"), sources, offered)
    }
}
