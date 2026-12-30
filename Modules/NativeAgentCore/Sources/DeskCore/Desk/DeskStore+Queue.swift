import NativeAgentShared
import Foundation
import PersistenceCore
import NativeAgentCore
// Blueprint: | `DeskStore+Queue.swift` | Match and file queue steps and open pursuits with their committed choices and moves |
extension DeskStore {
    func addQueueStep(_ incoming: DeskStep, replacing: MyQueue.Entry? = nil, matchingWords: Bool = true, resumeRun: String? = nil,
                      capturing: Bool = false, addition: String? = nil, handingBack: Bool = false, echo: Bool = false, blockedOn: [String] = []) async throws
        -> MyQueue.Filing {
        try await DurableFiles.withFileLock(opsPath) {
            let held = try await readHeldUnlocked(), feed = held.feed
            let state = feed.state
            let same: MyQueue.Entry?
            if let replacing {
                guard let current = state.items.first(where: { $0.handle == replacing.item.handle }).flatMap(MyQueue.entry),
                      current.item.updatedAt == replacing.item.updatedAt else { throw MyQueue.Superseded() }
                same = current
            } else if let resumeRun {
                same = state.items.lazy.filter { MyQueue.resumeRun(findingKey: $0.findingKey) == resumeRun }
                    .compactMap(MyQueue.entry).max { $0.item.updatedAt < $1.item.updatedAt }
            } else if matchingWords {
                let words = Self.equivalentDeskText(incoming.words, preservingPunctuation: true)
                same = state.items.lazy.compactMap(MyQueue.entry).filter {
                    $0.item.isOwnWork == (incoming.ownWork == true) && Self.sameCommitment($0.step, incoming)
                        && Self.equivalentDeskText($0.step.words, preservingPunctuation: true) == words
                }.max { $0.item.updatedAt < $1.item.updatedAt }
            } else { same = nil }
            var step = incoming
            let promisedAt = capturing ? incoming.filedAt : nil
            step.lifeID = try DataRootLife.current(in: dataRoot)
            if let same {
                if incoming.source != nil, replacing == nil { step = same.step }
                if replacing == nil, same.step.sourceTime != nil {
                    step.when = same.step.when
                    step.sourceTime = same.step.sourceTime
                }
                if replacing == nil {
                    step.needs = same.step.needs
                    step.needSources = same.step.needSources
                    step.needSourceIssue = same.step.needSourceIssue
                    step.room = same.step.room
                }
                if replacing != nil, step.needs == same.step.needs { step.room = same.step.room }
                if replacing == nil { step.quietReport = same.step.quietReport }
                if replacing == nil { step.aim = step.aim ?? same.step.aim }
                step.promiseCaptures = incoming.promiseCaptures
                step.prove = incoming.prove
                (step.peers, step.elevated, step.fileAccessCeiling) = (same.step.peers, same.step.elevated, same.step.fileAccessCeiling)
                step.narrow(peers: incoming.peers, elevated: incoming.elevated, access: incoming.fileAccessCeiling)
                step.preserveOrigin(of: same.step)
                if capturing {
                    step.declaredWait = incoming.declaredWait
                    if let promisedAt {
                        step.filedAt = promisedAt
                        step.filedRow = incoming.filedRow
                    }
                }
                if replacing == nil { step.best = step.best ?? same.step.best }
                if incoming.source == nil, replacing == nil, case .userWrites? = MyQueue.When(step.when, card: step.card) {
                    step.filedAt = DeskClock.commitStamp(notBefore: feed.maxCommittedTs)
                }
                if step.when != same.step.when || step.sourceTime != same.step.sourceTime || step.card != same.step.card || step.rhythm != same.step.rhythm {
                    if step.status?.isCardRelease == true { step.status = nil }
                    step.filedAt = promisedAt ?? DeskClock.commitStamp(notBefore: feed.maxCommittedTs)
                } else if step.status == nil || step.status?.isCardRelease == true,
                          case .afterCard(let card)? = MyQueue.when(same), MyQueue.cardIsReleased(same, card: card) {
                    step.status = .cardReleased(card)
                }
                if step == same.step, !handingBack, Set(blockedOn).isSubset(of: same.item.blockedOn) {
                    guard let entry = held.now.items.first(where: { $0.handle == same.item.handle }).flatMap(MyQueue.entry) else {
                        throw MyQueue.Superseded()
                    }
                    return MyQueue.Filing(entry, .reused, in: held.now, root: dataRoot)
                }
                try checkHoldsUnlocked([same.item], in: state)
            } else {
                step.filedAt = promisedAt ?? DeskClock.commitStamp(notBefore: feed.maxCommittedTs)
            }
            let title = step.title(dataRoot: dataRoot)
            let handle = same?.item.handle ?? DeskClock.newHandle()
            var bodies = try Self.queueStepBodies(step, after: same?.step, title: title, resumeRun: resumeRun, in: feed.reduction)
            if handingBack, let same {
                bodies.append(same.item.handBack)
                bodies.append(.setStatus(status: .todo, blockedReason: nil, waitingOn: nil, progress: nil, assignee: nil, laneOf: nil))
            }
            if !blockedOn.isEmpty {
                let proposed = Self.normalizeBlockers((same?.item.blockedOn ?? []) + blockedOn)
                bodies.append(.setBlockedOn(handles: proposed))
            }
            if let addition { bodies.append(.appendNote(text: addition, author: "agent")) }
            if let same, !same.item.isPursuit, same.item.title != title, !capturing || title == step.withheldTitle {
                bodies.append(.updateTitle(title: title, summary: nil))
            }
            if echo { bodies.append(.markHandled(through: nil)) }
            let ops = bodies.map { DeskOp(handle: handle, body: $0) }
            for op in ops {
                try Self.validateHierarchyTransition(op, in: state)
                try Self.validatePursuitInvariants(op, in: state, viaGenericPath: false)
            }
            let committed = try await commitUnlocked(ops, feed: feed)
            guard let entry = committed.state.items.first(where: { $0.handle == handle }).flatMap(MyQueue.entry) else {
                throw DeskError.unknownHandle(handle)
            }
            return MyQueue.Filing(entry, same == nil ? .added : .updated, in: committed.state, root: dataRoot, previous: same?.step.best)
                .markingChoice(in: dataRoot)
        }
    }
    private static func sameCommitment(_ open: DeskStep, _ incoming: DeskStep) -> Bool {
        func destination(_ route: JSONValue?) -> JSONValue? {
            guard var fields = route?.objectValue else { return route }
            for key in ["replyTo", "correlationId", "workIdentity", "answerExperienceID", "declaredRemote", "senderIsNotOwner", "senderSigned"] { fields[key] = nil }
            return .object(fields)
        }
        if let wait = incoming.declaredWait {
            guard open.waitsFor(wait) else { return false }
        } else if incoming.source == nil, open.declaredWait != nil { return false }
        let sameTime = incoming.sourceTime.map { open.sourceTime?.follows($0) == true }
            ?? (open.sourceTime == nil && open.when == incoming.when)
        return open.origin == incoming.origin && open.session == incoming.session
            && destination(open.replyRoute) == destination(incoming.replyRoute)
            && (incoming.source != nil || open.needs == incoming.needs)
            && sameTime && open.card == incoming.card && open.rhythm == incoming.rhythm
            && open.action == incoming.action && open.say == incoming.say && open.until == incoming.until
            && (open.aim == incoming.aim || open.aim == nil || incoming.aim == nil)
    }
    private static func queueStepBodies(_ step: DeskStep, after previous: DeskStep?, title: String, resumeRun: String?,
                                        in reduction: Reduction) throws -> [DeskOpBody] {
        var bodies: [DeskOpBody] = []
        if previous == nil {
            let alias = try nextAlias(parentHandle: nil, parentAlias: nil, in: reduction)
            bodies.append(.createItem(alias: alias, kind: .plan, project: MyQueue.project, title: title,
                parent: nil, summary: nil, assignee: nil, laneOf: nil, origin: .agent, pursuit: nil,
                findingKey: resumeRun.map { "ability.resume:" + $0 }))
            bodies.append(.setStatus(status: .todo, blockedReason: nil, waitingOn: nil,
                progress: nil, assignee: nil, laneOf: nil))
        }
        bodies.append(.addRef(ref: DeskRef(kind: .step(step))))
        if step.action != previous?.action {
            let note = try step.action.map { "Habit bound: " + (try $0.serialize(pretty: false)) } ?? "Habit dropped."
            bodies.append(.appendNote(text: note, author: "agent"))
        }
        return bodies
    }
    @discardableResult
    public func openPursuit(
        project: String,
        title: String,
        pursuit: Pursuit,
        firstStep: DeskStep,
        summary: String? = nil
    ) async throws -> (pursuit: DeskItem, filing: MyQueue.Filing?) {
        guard firstStep.words.trimmedNonEmpty != nil else {
            throw DeskError.pursuitFieldMissing(reason: "first step is empty")
        }
        let cares = Set(pursuit.evidence.citations.compactMap { citation -> String? in
            if case .care(let id) = citation { return id }
            return nil
        })
        let same: @Sendable (String, String) -> Bool = { Self.equivalentDeskText($0) == Self.equivalentDeskText($1) }
        return try await DurableFiles.withFileLock(opsPath) {
            let held = try await readHeldUnlocked(), feed = held.feed
            let current = held.now
            let cited = Self.agentPursuits(citing: cares, in: current)
            if let refused = cited.first(where: \.refusedByUser) {
                throw DeskError.pursuitCareCanceled(handle: refused.handle)
            }
            if let open = cited.first(where: { item in
                guard !item.status.isTerminal, let held = item.pursuit else { return false }
                return same(item.title, title) && same(held.why, pursuit.why) && same(held.aim.met, pursuit.aim.met)
                    && same(held.aim.against ?? "", pursuit.aim.against ?? "")
                    && same(held.aim.unless ?? "", pursuit.aim.unless ?? "")
            }) {
                let entry = MyQueue.entry(open) ?? current.items.first { $0.laneOf == open.handle && !$0.status.isTerminal }.flatMap(MyQueue.entry)
                return (open, entry.map { MyQueue.Filing($0, .reused, in: current, root: dataRoot) })
            }
            let alias = try Self.nextAlias(parentHandle: nil, parentAlias: nil, in: feed.reduction)
            let handle = DeskClock.newHandle()
            let opening = DeskOp(
                handle: handle,
                body: .openPursuit(
                    alias: alias, project: project, title: title,
                    summary: summary, pursuit: pursuit, notify: NotifyPolicy()
                )
            )
            var step = firstStep
            step.lifeID = try DataRootLife.current(in: dataRoot)
            let stamp = DeskClock.commitStamp(notBefore: feed.maxCommittedTs)
            step.filedAt = stamp
            if let wait = firstStep.declaredWait {
                try MyQueue.checkTime(wait)
                step.causalWait = try MyQueue.resolvedWait(wait, in: current, stamp: stamp)
            }
            let ops = [opening, DeskOp(handle: handle, body: .addRef(ref: DeskRef(kind: .step(step))))]
            try Self.validatePursuitInvariants(opening, in: current, viaGenericPath: false)
            let after = try await commitUnlocked(ops, feed: feed).state
            guard let created = after.items.first(where: { $0.handle == handle }) else {
                throw DeskError.unknownHandle(handle)
            }
            guard let entry = MyQueue.entry(created) else { throw DeskError.unknownHandle(handle) }
            return (created, MyQueue.Filing(entry, .added, in: after, root: dataRoot).markingChoice(in: dataRoot))
        }
    }
}
