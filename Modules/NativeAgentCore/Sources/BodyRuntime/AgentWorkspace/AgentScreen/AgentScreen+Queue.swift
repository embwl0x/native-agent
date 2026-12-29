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
            case .agent, .event(.review), .event(.change), .event(.moment(.at)): return "queue:" + item.handle
            default: return nil
            }
        }
        for item in items where item.isPursuit {
            if let decision = MyQueue.PursuitReturn(item, in: items), try decision.pending(dataRoot: dataRoot) {
                context.pursuitReturns[item.handle] = decision
            }
        }
        let record = ExperienceStore.at(dataRoot)
        context.latestOccurrences = try await record.latestMomentOccurrences(subjects: subjects)
        context.lastEnded = try await record.lastReturnEnds(on: subjects.map { WorkConversation.id(String($0.dropFirst("queue:".count))) })
            .reduce(into: [:]) { ends, row in WorkConversation.handle(row.key).map { ends[$0] = row.value } }
        return context
    }

    package struct QueueCard: Sendable {
        let decision: String?
        let completed: Bool

        static let waiting = Self(decision: nil, completed: false)
    }

    private enum Standing {
        case approval(ApprovalRecord), interaction(InlineInteraction)

        var id: String {
            switch self {
            case .approval(let approval): approval.id
            case .interaction(let card): card.id
            }
        }
    }

    private static func standing(_ card: String, dataRoot: URL) async throws -> Standing? {
        do { return .approval(try await ApprovalInbox(root: dataRoot).standing(card)) } catch ApprovalInboxError.notFound {}
        guard let matter = try await ExperienceStore.at(dataRoot).experience("interaction:" + card) else { return nil }
        guard let ref = matter.evidence.first(where: { $0.id == card && $0.source.hasPrefix(Matter.conversations) }),
              let session = NativeAgentChatSessionID.normalizedPathComponent(String(ref.source.dropFirst(Matter.conversations.count))) else {
            throw PersistenceCoreError.ioFailure("Interaction \(card) has no originating conversation evidence.")
        }
        let path = dataRoot.appendingPathComponent(Matter.messages(session) + ".jsonl")
        let life = try DataRootLife.current(in: dataRoot)
        let read = try await StandingTranscripts.saved(at: path), rows = read.rows.filter(\.isCard)
        func saved(_ id: String) throws -> InlineInteraction? {
            try rows.first { $0.row.interactionID == id }
                .flatMap { try InlineInteractionWire.checkedCard(in: .object($0.opened()), lifeID: life) }
        }
        guard var found = try saved(card) else {
            throw read.cardMayBeUnread ?? PersistenceCoreError.ioFailure("Interaction \(card) is missing from its originating conversation.")
        }
        var seen: Set<String> = [card]
        while let next = found.replacedBy, seen.insert(next).inserted, let taken = try saved(next) { found = taken }
        return .interaction(found)
    }

    static func cardAnswer(_ row: Experience, dataRoot: URL) async throws -> String? {
        guard let ref = row.owes["decide"]?.evidence else { return nil }
        if ref.source == Matter.approvals { return row.outcome?.status }
        guard ref.source.hasPrefix(Matter.conversations), case .interaction(let card)? = try await standing(ref.id, dataRoot: dataRoot),
              card.id == ref.id else { return nil }
        switch card.state {
        case .settled(let outcome): return TurnSecretRedactor.redactText(outcome.summary)
        case .declined: return "declined"
        default: return nil
        }
    }

    package static func queueCard(_ card: String, dataRoot: URL) async throws -> QueueCard? {
        switch try await standing(card, dataRoot: dataRoot) {
        case nil: return nil
        case .approval(let approval):
            guard approval.replacedBy == nil, approval.status == "resolved", let decision = approval.decision,
                  decision != "approved" || approval.executedAction != nil else {
                return .waiting
            }
            if approval.payload.objectValue?["kind"] == .string("chat_tool_approval") {
                if ApprovalInbox.continuationIsPending(approval)
                    || ApprovalInbox.continuationClaimIsOpen(approval)
                    || ApprovalInbox.continuationOutcomeIsUnknown(approval) { return .waiting }
            }
            return QueueCard(decision: approval.takenBack ? takenBack : decision, completed: approvalCompleted(approval))
        case .interaction(let card):
            guard card.replacedBy == nil else { return .waiting }
            if let state = card.continuation?.state, [.waiting, .claimed, .replaying].contains(state) { return .waiting }
            switch card.state {
            case .settled: return QueueCard(decision: "approved", completed: true)
            case .declined: return QueueCard(decision: "declined", completed: false)
            default: return .waiting
            }
        }
    }

    private static func cardsSettled(by card: String, in state: DeskState, dataRoot: URL) async -> Set<String> {
        let held = Set(MyQueue.entries(state).compactMap { entry -> String? in
            if case .afterCard(let held)? = MyQueue.when(entry) { held } else { nil }
        }).subtracting([card])
        var settled: Set<String> = [card]
        for earlier in held where (try? await standing(earlier, dataRoot: dataRoot))?.id == card { settled.insert(earlier) }
        return settled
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

    package static let takenBack = "taken back"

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
        guard entry.peerBorn || entry.item.isPursuit || entry.item.title == entry.step.title(dataRoot: store.dataRoot) else { return .changed }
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
        let settled = await cardsSettled(by: card, in: state, dataRoot: dataRoot)
        for entry in MyQueue.entries(state) {
            guard case .afterCard(let card)? = MyQueue.when(entry), settled.contains(card) else { continue }
            guard !handoff.contains(where: { $0.item.handle == entry.item.handle && $0.item.updatedAt == entry.item.updatedAt }) else { continue }
            sources += entry.step.peers + entry.step.elevated
            let queued = "\(entry.name) \"\(entry.step.words)\""
            let habitCeiling = entry.step.action == nil ? nil : entry.step.fileAccessCeiling
            let ready = plan.byHandle[entry.item.handle]?.isReady == true
            let takesStep = handOff && ready && !entry.item.takesRounds && !MyQueue.isOver(entry, at: now)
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
