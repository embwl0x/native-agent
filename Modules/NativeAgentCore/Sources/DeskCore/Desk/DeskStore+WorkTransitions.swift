import NativeAgentShared
import Darwin
import Foundation
import PersistenceCore
import NativeAgentCore
import Synchronization
// Blueprint: | `DeskStore+WorkTransitions.swift` | Locked work creation, bounded reservations, idempotent receipts and `updateTitle` |
extension DeskStore {
    @discardableResult
    public func createItem(
        kind: DeskKind,
        project: String,
        title: String,
        parent: String? = nil,
        summary: String? = nil,
        assignee: String? = nil,
        laneOf: String? = nil,
        deferUntil: String? = nil,
        step: DeskStep? = nil
    ) async throws -> DeskItem {
        try await createOrReuseEquivalentItem(kind: kind, project: project, title: title, parent: parent, summary: summary,
            assignee: assignee, laneOf: laneOf, deferUntil: deferUntil, step: step, reuseEquivalent: false).item
    }
    public func createOrReuseEquivalentItem(
        kind: DeskKind,
        project: String,
        title: String,
        parent: String? = nil,
        summary: String? = nil,
        assignee: String? = nil,
        laneOf: String? = nil,
        deferUntil: String? = nil,
        step: DeskStep? = nil,
        reuseEquivalent: Bool = true,
        note: (text: String, author: String)? = nil
    ) async throws -> CreateResult {
        try await createItemTransaction(
            kind: kind, project: project, title: title, parent: parent, summary: summary,
            assignee: assignee, laneOf: laneOf, reuseEquivalent: reuseEquivalent, note: note,
            refs: step.map { [DeskRef(kind: .step($0))] } ?? [], deferUntil: deferUntil
        )
    }
    public func fileSystemItem(
        kind: DeskKind,
        project: String,
        title: String,
        summary: String?,
        assignee: String?,
        waitingOn: String? = nil,
        findingKey: String,
        note: String,
        refs: [DeskRef],
        reopen: Bool = false,
        refreshRefs: Bool = false
    ) async throws -> CreateResult {
        try await createItemTransaction(
            kind: kind, project: project, title: title, parent: nil, summary: summary,
            assignee: assignee, laneOf: nil, reuseEquivalent: false,
            origin: .system, note: (note, "system"), findingKey: findingKey, refs: refs, reopenKeyed: reopen,
            refreshRefs: refreshRefs, waitingOn: waitingOn
        )
    }
    func addQueueStep(_ incoming: DeskStep, replacing: MyQueue.Entry? = nil, matchingWords: Bool = true, resumeRun: String? = nil,
                      capturing: Bool = false, addition: String? = nil, handingBack: Bool = false, blockedOn: [String] = []) async throws
        -> (entry: MyQueue.Entry, change: MyQueue.Change) {
        try await DurableFiles.withFileLock(opsPath) {
            let feed = try await readFeedUnlocked()
            let state = feed.state
            if replacing == nil, let id = incoming.scheduledJobID,
               let item = state.items.first(where: { $0.step?.scheduledJobID == id }), let step = item.step {
                if !item.status.isTerminal,
                   step.words != incoming.words || step.when != incoming.when || step.rhythm != incoming.rhythm
                    || step.until != incoming.until || step.aim != incoming.aim || step.say != incoming.say || step.clockStart != incoming.clockStart
                    || step.status != incoming.status {
                    throw ToolFailureError("""
                        Scheduled intention \(id) changed before its migration committed. Reconcile its Desk step and source job before \
                        relaunching; no scheduler work was retired.
                        """, effects: .none)
                }
                return (MyQueue.Entry(item: item, step: step), .reused)
            }
            let same: MyQueue.Entry?
            if let replacing {
                guard let current = state.items.first(where: { $0.handle == replacing.item.handle }).flatMap(MyQueue.entry),
                      current.item.updatedAt == replacing.item.updatedAt else { throw MyQueue.Superseded() }
                same = current
            } else if let resumeRun {
                same = state.items.lazy.filter { MyQueue.resumeRun(findingKey: $0.findingKey) == resumeRun }
                    .compactMap(MyQueue.entry).max { $0.item.updatedAt < $1.item.updatedAt }
            } else if incoming.scheduledJobID == nil && matchingWords {
                let words = Self.equivalentDeskText(incoming.words, preservingPunctuation: true)
                same = state.items.lazy.compactMap(MyQueue.entry).filter {
                    $0.item.isOwnWork == (incoming.ownWork == true) && Self.sameCommitment($0.step, incoming)
                        && Self.equivalentDeskText($0.step.words, preservingPunctuation: true) == words
                }.max { $0.item.updatedAt < $1.item.updatedAt }
            } else { same = nil }
            var step = incoming
            step.lifeID = try DataRootLife.current(in: dataRoot)
            if let same {
                if incoming.source != nil, replacing == nil { step = same.step }
                if replacing == nil, same.step.sourceTime != nil {
                    step.when = same.step.when
                    step.sourceTime = same.step.sourceTime
                }
                if replacing == nil { step.quietReport = same.step.quietReport }
                if replacing == nil { step.aim = step.aim ?? same.step.aim }
                step.promiseCaptures = incoming.promiseCaptures
                step.prove = incoming.prove
                (step.peers, step.elevated, step.fileAccessCeiling) = (same.step.peers, same.step.elevated, same.step.fileAccessCeiling)
                step.narrow(peers: incoming.peers, elevated: incoming.elevated, access: incoming.fileAccessCeiling)
                step.preserveOrigin(of: same.step)
                if replacing == nil { step.best = step.best ?? same.step.best }
                if step.causalWait != nil, step.action != nil || step.say != nil || step.rhythm != nil {
                    throw ToolFailureError("Clear wait_for before binding a habit, fixed speech or a repeating rhythm.",
                                           argumentPath: "$.wait_for", effects: .none)
                }
                if incoming.source == nil, replacing == nil, case .userWrites? = MyQueue.When(step.when, card: step.card) {
                    step.filedAt = DeskClock.commitStamp(notBefore: feed.maxCommittedTs)
                }
                if step.when != same.step.when || step.sourceTime != same.step.sourceTime || step.card != same.step.card || step.rhythm != same.step.rhythm {
                    if step.status?.isCardRelease == true { step.status = nil }
                    step.filedAt = DeskClock.commitStamp(notBefore: feed.maxCommittedTs)
                } else if step.status == nil || step.status?.isCardRelease == true,
                          case .afterCard(let card)? = MyQueue.when(same), MyQueue.cardIsReleased(same, card: card) {
                    step.status = .cardReleased(card)
                }
                if step == same.step, !handingBack, Set(blockedOn).isSubset(of: same.item.blockedOn) { return (same, .reused) }
                if replacing == nil, let conflict = try await runHold(same.item.handle) { throw conflict }
            } else {
                step.filedAt = DeskClock.commitStamp(notBefore: feed.maxCommittedTs)
            }
            let title = step.title(dataRoot: dataRoot)
            let handle = same?.item.handle ?? DeskClock.newHandle()
            let opening: QueueStepOpening? = try same == nil ? QueueStepOpening(
                alias: Self.nextAlias(parentHandle: nil, parentAlias: nil, in: feed.reduction), title: title,
                findingKey: resumeRun.map { "ability.resume:" + $0 }) : nil
            var bodies = try Self.queueStepBodies(step, opening: opening, after: same?.step)
            if handingBack, let same {
                bodies.append(same.item.handBack)
                bodies.append(.setStatus(status: .todo, blockedReason: nil, waitingOn: nil, progress: nil, assignee: nil, laneOf: nil))
            }
            if !blockedOn.isEmpty {
                let proposed = Self.normalizeBlockers((same?.item.blockedOn ?? []) + blockedOn)
                try Self.validateBlockedOn(handle: handle, proposed: proposed, in: state)
                bodies.append(.setBlockedOn(handles: proposed))
            }
            if let addition { bodies.append(.appendNote(text: addition, author: "agent")) }
            if let same, !same.item.isPursuit, same.item.title != title, !capturing || title == step.withheldTitle {
                bodies.append(.updateTitle(title: title, summary: nil))
            }
            let ops = bodies.map { DeskOp(handle: handle, body: $0) }
            for op in ops {
                try Self.validateHierarchyTransition(op, in: state)
                try Self.validatePursuitInvariants(op, in: state, viaGenericPath: false)
            }
            let committed = try await commitUnlocked(ops, feed: feed, atomicBatch: (capturing || !blockedOn.isEmpty || step.causalWait != nil) && ops.count > 1)
            guard let entry = committed.state.items.first(where: { $0.handle == handle }).flatMap(MyQueue.entry) else {
                throw DeskError.unknownHandle(handle)
            }
            return (entry, same == nil ? .added : .updated)
        }
    }
    private static func sameCommitment(_ open: DeskStep, _ incoming: DeskStep) -> Bool {
        func destination(_ route: JSONValue?) -> JSONValue? {
            guard var fields = route?.objectValue else { return route }
            for key in ["replyTo", "correlationId", "workIdentity", "answerExperienceID", "declaredRemote", "senderIsNotOwner"] { fields[key] = nil }
            return .object(fields)
        }
        if let wait = incoming.causalWait {
            guard open.waitsFor(wait.trigger, sourceTime: wait.sourceTime) else { return false }
        } else if incoming.source == nil, open.causalWait != nil { return false }
        let sameTime = incoming.sourceTime.map { open.sourceTime?.follows($0) == true }
            ?? (open.sourceTime == nil && open.when == incoming.when)
        return open.origin == incoming.origin && open.session == incoming.session
            && destination(open.replyRoute) == destination(incoming.replyRoute)
            && sameTime && open.card == incoming.card && open.rhythm == incoming.rhythm
            && open.action == incoming.action && open.say == incoming.say && open.until == incoming.until
            && (open.aim == incoming.aim || open.aim == nil || incoming.aim == nil)
    }
    struct QueueStepOpening {
        let alias: String
        let title: String
        let findingKey: String?
    }
    static func queueStepBodies(_ step: DeskStep, opening: QueueStepOpening?, after previous: DeskStep?) throws -> [DeskOpBody] {
        var bodies: [DeskOpBody] = []
        if let opening {
            bodies.append(.createItem(alias: opening.alias, kind: .plan, project: MyQueue.project, title: opening.title,
                parent: nil, summary: nil, assignee: nil, laneOf: nil, origin: .agent, pursuit: nil,
                findingKey: opening.findingKey))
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
    private func createItemTransaction(
        kind: DeskKind,
        project: String,
        title: String,
        parent: String?,
        summary: String?,
        assignee: String?,
        laneOf: String?,
        reuseEquivalent: Bool,
        origin: DeskOrigin = .owner,
        note: (text: String, author: String)? = nil,
        findingKey: String? = nil,
        refs: [DeskRef] = [],
        reopenKeyed: Bool = false,
        refreshRefs: Bool = false,
        waitingOn: String? = nil,
        deferUntil: String? = nil
    ) async throws -> CreateResult {
        let projectKey = Self.equivalentDeskText(project)
        guard projectKey != MyQueue.project else {
            throw DeskError.queueCreationRequiresQueuePath
        }
        let (agentName, assignee) = withAgentIdentity(assignee)
        let refs = try refs.map(beginStep)
        return try await DurableFiles.withFileLock(opsPath) {
            let feed = try await readFeedUnlocked()
            var reduction = feed.reduction
            let priorState = feed.state
            var parentAlias: String?
            if let parent {
                guard let live = priorState.items.first(where: { $0.handle == parent }) else {
                    throw DeskError.unknownHandle(parent)
                }
                guard !live.status.isTerminal else {
                    throw DeskError.childRefusedTerminalParent(parentHandle: parent)
                }
                parentAlias = live.alias
            }
            let ownWork = refs.contains { ref in
                if case .step(let step) = ref.kind { return step.ownWork == true }
                return false
            }
            lazy var assigneeKey = Self.equivalentDeskText(assignee)
            lazy var titleKey = Self.equivalentDeskText(title)
            if reuseEquivalent {
                let matches = priorState.items.filter {
                    !$0.status.isTerminal && $0.kind == kind && $0.isOwnWork == ownWork
                        && $0.parent == parent && $0.laneOf == laneOf
                        && Self.equivalentDeskText(Self.agentIdentity($0.assignee, agent: agentName)) == assigneeKey
                        && Self.equivalentDeskText($0.project) == projectKey
                        && Self.equivalentDeskText($0.title) == titleKey
                }
                if let existing = matches.first {
                    var ops: [DeskOp] = []
                    if let note {
                        let assigned = Self.agentIdentity(existing.assignee, agent: agentName) ?? ""
                        guard matches.count == 1, assigned.caseInsensitiveCompare(assignee ?? "") == .orderedSame,
                              existing.title.caseInsensitiveCompare(title) == .orderedSame,
                              existing.project.caseInsensitiveCompare(project) == .orderedSame else {
                            throw ToolFailureError("I found similar work. Use desk.note with the exact number or allow_duplicate for new work.",
                                argumentPath: "$.title", effects: .none, code: "invalid_input")
                        }
                        if existing.notes.last?.text != note.text || existing.notes.last?.author != note.author {
                            let op = DeskOp(handle: existing.handle, body: .appendNote(text: note.text, author: note.author))
                            try Self.validateHierarchyTransition(op, in: priorState)
                            try Self.validatePursuitInvariants(op, in: priorState, viaGenericPath: false)
                            ops.append(op)
                        }
                    }
                    if let deferUntil { ops.append(try Self.deferOp(existing.handle, until: deferUntil)) }
                    guard !ops.isEmpty else { return CreateResult(item: existing, reusedEquivalent: true) }
                    if let conflict = try await runHold(existing.handle) { throw conflict }
                    let committed = try await commitUnlocked(ops, feed: feed, atomicBatch: ops.count > 1)
                    guard let item = committed.state.items.first(where: { $0.handle == existing.handle }) else {
                        throw DeskError.unknownHandle(existing.handle)
                    }
                    return CreateResult(item: item, reusedEquivalent: true, committed: committed.ops)
                }
            }
            let keyed = findingKey.map { key in
                priorState.items.filter { $0.project == project && $0.findingKey == key }
            } ?? []
            if !reopenKeyed, keyed.isEmpty, let findingKey,
               let archived = try await self.archivedRecords().first(where: { $0.project == project && $0.findingKey == findingKey }) {
                throw DeskError.findingArchived(handle: archived.handle)
            }
            if !reopenKeyed, let existing = keyed.first,
               existing.status.isTerminal || DeskNextMove.party(existing, dataRoot: dataRoot) == .owner {
                return CreateResult(item: existing, reusedEquivalent: true)
            }
            if let existing = keyed.first(where: { !$0.status.isTerminal }) ?? keyed.first {
                var bodies: [DeskOpBody] = []
                if existing.status.isTerminal {
                    bodies.append(.setStatus(status: .watch, blockedReason: nil, waitingOn: nil,
                        progress: nil, assignee: nil, laneOf: nil))
                }
                var incomingRefs = refs
                if let index = incomingRefs.lastIndex(where: { $0.kind.token == "step" }),
                   case .step(var step) = incomingRefs[index].kind {
                    if let previous = existing.step {
                        step.preserveOrigin(of: previous)
                        step.best = step.best ?? previous.best
                        step.lifeID = previous.lifeID
                    }
                    incomingRefs[index].kind = .step(step)
                    if !refreshRefs && step != existing.step {
                        bodies.append(.addRef(ref: DeskRef(kind: .step(step))))
                    }
                } else if refreshRefs, let previous = existing.refs.last(where: { $0.kind.token == "step" }),
                          case .step(let step) = previous.kind, !step.promiseCaptures.isEmpty || step.causalWait != nil {
                    incomingRefs.append(previous)
                }
                let nextTitle = existing.title != title ? title : nil
                let nextSummary = summary?.isEmpty == false && existing.summary != summary ? summary : nil
                let nextRefs = refreshRefs && existing.refs.map(\.kind) != incomingRefs.map(\.kind) ? incomingRefs : nil
                if nextTitle != nil || nextSummary != nil || nextRefs != nil {
                    bodies.append(.updateTitle(title: nextTitle, summary: nextSummary, refs: nextRefs))
                }
                let ops = bodies.map { DeskOp(handle: existing.handle, body: $0) }
                for op in ops { try Self.validateHierarchyTransition(op, in: priorState) }
                reduction.apply(ops[...])
                guard let staged = reduction.item(existing.handle) else {
                    throw DeskError.unknownHandle(existing.handle)
                }
                let newRefs = if !refreshRefs && !staged.status.isTerminal && DeskNextMove.party(staged, dataRoot: dataRoot) != .owner {
                    Self.missingFilingRefOps(refs, for: staged)
                } else { [DeskOp]() }
                let updates = ops + newRefs
                guard !updates.isEmpty else {
                    return CreateResult(item: existing, reusedEquivalent: true)
                }
                let committed = try await commitUnlocked(updates, feed: feed)
                guard let item = committed.state.items.first(where: { $0.handle == existing.handle }) else {
                    throw DeskError.unknownHandle(existing.handle)
                }
                return CreateResult(item: item, reusedEquivalent: true)
            }
            let alias = try Self.nextAlias(parentHandle: parent, parentAlias: parentAlias, in: feed.reduction)
            let handle = DeskClock.newHandle()
            let create = DeskOp(handle: handle, body: .createItem(
                alias: alias, kind: kind, project: project, title: title, parent: parent, summary: summary,
                assignee: assignee, laneOf: laneOf,
                origin: origin, pursuit: nil, findingKey: findingKey
            ))
            try Self.validateHierarchyTransition(create, in: priorState)
            try Self.validatePursuitInvariants(create, in: priorState, viaGenericPath: true)
            var ops = [create]
            if let waitingOn {
                var staged = reduction
                staged.apply(ops[...])
                if let created = staged.item(handle) {
                    ops.append(DeskOp(handle: handle,
                        body: .setStatus(status: created.status, blockedReason: nil, waitingOn: waitingOn,
                            progress: nil, assignee: assignee, laneOf: laneOf)))
                }
            }
            if let note { ops.append(DeskOp(handle: handle, body: .appendNote(text: note.text, author: note.author))) }
            ops += refs.map { DeskOp(handle: handle, body: .addRef(ref: $0)) }
            if !refreshRefs, refs.count > Self.refsCap {
                reduction.apply(ops[...])
                if let staged = reduction.item(handle), !staged.status.isTerminal {
                    ops += Self.missingFilingRefOps(refs, for: staged)
                }
            }
            if let deferUntil { ops.append(try Self.deferOp(handle, until: deferUntil)) }
            let committed = try await commitUnlocked(ops, feed: feed, atomicBatch: deferUntil != nil || (note != nil && findingKey == nil))
            guard let created = committed.state.items.first(where: { $0.handle == handle }) else {
                throw DeskError.unknownHandle(handle)
            }
            return CreateResult(item: created, reusedEquivalent: false, committed: committed.ops)
        }
    }
    static func deferOp(_ handle: String, until: String?) throws -> DeskOp {
        let trimmed = until?.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = (trimmed?.isEmpty == false) ? trimmed : nil
        if let value, !DeskClock.isParseableDate(value) {
            throw DeskError.deferUntilUnparseable(handle: handle, value: value)
        }
        return DeskOp(handle: handle, body: .setDeferUntil(until: value))
    }
    private static func missingFilingRefOps(_ refs: [DeskRef], for item: DeskItem) -> [DeskOp] {
        var kinds = item.refs.map(\.kind)
        var ops: [DeskOp] = []
        for ref in refs where ref.kind.token != "step" && !kinds.contains(ref.kind) {
            kinds.append(ref.kind)
            ops.append(DeskOp(handle: item.handle, body: .addRef(ref: ref)))
        }
        return ops
    }
    public static func equivalentDeskText(_ value: String?, preservingPunctuation: Bool = false) -> String {
        let folded = (value ?? "")
            .folding(
                options: [.caseInsensitive, .diacriticInsensitive],
                locale: Locale(identifier: "en_US_POSIX")
            )
        let text: String
        if preservingPunctuation {
            let end = folded.lastIndex { !$0.isWhitespace && !".!?…".contains($0) }
            text = end.map { String(folded[...$0]) } ?? ""
        } else {
            text = folded.unicodeScalars.map { scalar in
                CharacterSet.alphanumerics.contains(scalar) ? String(scalar) : " "
            }.joined()
        }
        return text
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }
    @discardableResult
    public func openPursuit(
        project: String,
        title: String,
        pursuit: Pursuit,
        firstStep: DeskStep,
        summary: String? = nil
    ) async throws -> (pursuit: DeskItem, step: MyQueue.Entry?, reused: Bool) {
        guard firstStep.words.trimmedNonEmpty != nil else {
            throw DeskError.pursuitFieldMissing(reason: "first step is empty")
        }
        let cares = Set(pursuit.evidence.citations.compactMap { citation -> String? in
            if case .care(let id) = citation { return id }
            return nil
        })
        let same: @Sendable (String, String) -> Bool = { Self.equivalentDeskText($0) == Self.equivalentDeskText($1) }
        return try await DurableFiles.withFileLock(opsPath) {
            let feed = try await readFeedUnlocked()
            let current = feed.state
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
                return (open, MyQueue.entry(open) ?? current.items.first { $0.laneOf == open.handle && !$0.status.isTerminal }.flatMap(MyQueue.entry), true)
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
            step.filedAt = DeskClock.commitStamp(notBefore: feed.maxCommittedTs)
            let ops = [opening, DeskOp(handle: handle, body: .addRef(ref: DeskRef(kind: .step(step))))]
            try Self.validatePursuitInvariants(opening, in: current, viaGenericPath: false)
            let after = try await commitUnlocked(ops, feed: feed, atomicBatch: true).state
            guard let created = after.items.first(where: { $0.handle == handle }) else {
                throw DeskError.unknownHandle(handle)
            }
            return (created, MyQueue.entry(created), false)
        }
    }
    @discardableResult
    public func appendWorkReceipt(_ handle: String, receipt: String) async throws -> DeskOp {
        try await DurableFiles.withFileLock(opsPath) {
            let feed = try await readFeedUnlocked()
            let state = feed.state
            guard let item = state.items.first(where: { $0.handle == handle }) else {
                throw DeskError.unknownHandle(handle)
            }
            let op = DeskOp(
                handle: handle,
                body: item.isPursuit ? .workLog(receipt: receipt) : .appendNote(text: receipt, author: "agent")
            )
            try Self.validateHierarchyTransition(op, in: state)
            try Self.validatePursuitInvariants(op, in: state, viaGenericPath: false)
            return try await commitUnlocked([op], feed: feed).ops[0]
        }
    }
    package func withAgentIdentity(_ assignee: String?) -> (agent: String, assignee: String?) {
        guard let assignee else { return ("", nil) }
        let agent = PersonaCompiler.agentDisplayName(dataRoot: dataRoot)
        return (agent, Self.agentIdentity(assignee, agent: agent))
    }
    static func agentIdentity(_ assignee: String?, agent name: String) -> String? {
        guard let assignee, !name.isEmpty,
              assignee.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(name) == .orderedSame else { return assignee }
        return "agent"
    }
    @discardableResult
    public func setStatus(
        _ handle: String,
        status: DeskStatus,
        blockedReason: String? = nil,
        waitingOn: String? = nil,
        progress: DeskProgress? = nil,
        assignee: String? = nil,
        laneOf: String? = nil,
        note: String? = nil,
        chosenRead: DeskThing? = nil,
        sources: [String] = []
    ) async throws -> DeskOp {
        func normalized(_ value: String?, field: String) throws -> String? {
            guard let value else { return nil }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw DeskError.liveActivityMetadataEmpty(field: field)
            }
            return trimmed
        }
        let normalizedAssignee = withAgentIdentity(try normalized(assignee, field: "assignee")).assignee
        let normalizedLaneOf = try normalized(laneOf, field: "laneOf")
        var op = DeskOp(
            handle: handle,
            body: .setStatus(
                status: status,
                blockedReason: blockedReason,
                waitingOn: waitingOn,
                progress: progress,
                assignee: normalizedAssignee,
                laneOf: normalizedLaneOf
            )
        )
        op.chosenRead = chosenRead
        return try await appendValidated(op, note: note, sources: sources)
    }
    @discardableResult
    public func updateTitle(_ handle: String, title: String? = nil, summary: String? = nil) async throws -> DeskOp {
        try await appendValidated(DeskOp(handle: handle, body: .updateTitle(title: title, summary: summary)))
    }
    @discardableResult
    public func addRef(_ handle: String, ref: DeskRef) async throws -> DeskOp {
        try await appendValidated(DeskOp(handle: handle, body: .addRef(ref: beginStep(ref))))
    }
    func attachCapturedStepUnlocked(_ incoming: DeskStep, to expected: DeskItem, addition: String?, handingBack: Bool) async throws {
        let handle = expected.handle
        let feed = try await readFeedUnlocked()
        let state = feed.state
        guard let item = state.items.first(where: { $0.handle == handle }),
              item.updatedAt == expected.updatedAt else { throw MyQueue.Superseded() }
        var step = incoming
        step.filedAt = DeskClock.commitStamp(notBefore: item.updatedAt)
        let title = step.title(dataRoot: dataRoot)
        var ops: [DeskOp] = []
        if item.title != title, title == step.withheldTitle {
            ops.append(DeskOp(handle: handle, body: .updateTitle(title: title, summary: nil)))
        }
        if let addition { ops.append(DeskOp(handle: handle, body: .appendNote(text: addition, author: "agent"))) }
        if handingBack { ops.append(DeskOp(handle: handle, body: item.handBack)) }
        let ref = try beginStep(DeskRef(kind: .step(step)))
        ops.append(DeskOp(handle: handle, body: .addRef(ref: ref)))
        for op in ops {
            try Self.validateHierarchyTransition(op, in: state)
            try Self.validatePursuitInvariants(op, in: state, viaGenericPath: false)
        }
        try await commitUnlocked(ops, feed: feed, atomicBatch: ops.count > 1)
    }
    private func beginStep(_ incoming: DeskRef) throws -> DeskRef {
        var ref = incoming
        if case .step(var step) = ref.kind, step.lifeID == nil {
            step.lifeID = try DataRootLife.current(in: dataRoot)
            ref.kind = .step(step)
        }
        return ref
    }
    @discardableResult
    public func appendNote(_ handle: String, text: String, author: String = "system") async throws -> DeskOp {
        try await appendValidated(DeskOp(handle: handle, body: .appendNote(text: text, author: author)))
    }
    @discardableResult
    public func settleWaits(
        _ settlement: @escaping @Sendable (DeskItem) -> (note: String, status: DeskStatus, blockedReason: String?)?
    ) async throws -> [DeskOp] {
        let state = try await liveState()
        guard state.items.contains(where: { !$0.status.isTerminal && settlement($0) != nil }) else { return [] }
        return try await DurableFiles.withFileLock(opsPath) {
            let feed = try await readFeedUnlocked()
            var reduction = feed.reduction
            var state = feed.state
            var settled: [DeskOp] = []
            for item in state.items where !item.status.isTerminal {
                guard let answer = settlement(item) else { continue }
                let status = DeskOp(handle: item.handle, body: .setStatus(
                    status: answer.status, blockedReason: answer.blockedReason, waitingOn: nil,
                    progress: nil, assignee: nil, laneOf: nil))
                guard (try? Self.validateHierarchyTransition(status, in: state)) != nil else { continue }
                let start = settled.endIndex
                if !item.notes.contains(where: { $0.text == answer.note }) {
                    settled.append(DeskOp(handle: item.handle, body: .appendNote(text: answer.note)))
                }
                settled.append(status)
                reduction.apply(settled[start...])
                state = reduction.state
            }
            guard !settled.isEmpty else { return [] }
            return try await commitUnlocked(settled, feed: feed).ops
        }
    }
    @discardableResult
    public func appendNoteIfAbsent(
        _ handle: String,
        marker: String,
        text: String,
        author: String = "system",
        after: String? = nil,
        carriedOccurrence: String? = nil
    ) async throws -> DeskOp? {
        let normalizedMarker = marker.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedMarker.isEmpty, normalizedText.hasPrefix(normalizedMarker) else {
            throw DeskError.liveActivityMetadataEmpty(field: "idempotent note marker/text")
        }
        let cutoff = after.flatMap(DeskClock.parseISO)
        guard after == nil || cutoff != nil else {
            throw DeskError.liveActivityMetadataEmpty(field: "idempotent note boundary")
        }
        return try await DurableFiles.withFileLock(opsPath) {
            let feed = try await readFeedUnlocked()
            let state = feed.state
            guard let item = state.items.first(where: { $0.handle == handle }) else {
                throw DeskError.unknownHandle(handle)
            }
            guard !item.notes.contains(where: { note in
                if let carriedOccurrence {
                    guard note.author == author, note.text == normalizedText else { return false }
                    if let recorded = note.carriedOccurrence { return recorded == carriedOccurrence }
                }
                guard note.text.hasPrefix(normalizedMarker) else { return false }
                if let cutoff { return DeskClock.parseISO(note.ts).map { $0 > cutoff } ?? false }
                return true
            }) else {
                return nil
            }
            let op = DeskOp(
                handle: handle,
                body: .appendNote(text: normalizedText, author: author, carriedOccurrence: carriedOccurrence)
            )
            return try await commitUnlocked([op], feed: feed).ops[0]
        }
    }
    @discardableResult
    public func vetoPursuit(_ handle: String, note: String) async throws -> DeskOp? {
        let rationale = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rationale.isEmpty else {
            throw DeskError.pursuitFieldMissing(reason: "veto rationale is empty")
        }
        return try await DurableFiles.withFileLock(opsPath) {
            let feed = try await readFeedUnlocked()
            let state = feed.state
            guard let item = state.items.first(where: { $0.handle == handle }) else {
                throw DeskError.unknownHandle(handle)
            }
            guard item.isPursuit else { throw DeskError.notAPursuit(handle: handle) }
            if item.status == .canceled,
               item.notes.contains(where: { $0.text == rationale }) {
                return nil
            }
            guard !item.status.isTerminal || item.status == .canceled else {
                throw DeskError.vetoRefusedTerminal(handle: handle, status: item.status)
            }
            let op = DeskOp(
                handle: handle,
                body: .vetoPursuit(note: rationale)
            )
            try Self.validateHierarchyTransition(op, in: state)
            let steps = state.items.filter { $0.laneOf == handle && $0.project == MyQueue.project && !$0.status.isTerminal }.map {
                DeskOp(handle: $0.handle, body: .setStatus(status: .canceled, blockedReason: nil, waitingOn: nil,
                    progress: nil, assignee: nil, laneOf: nil))
            }
            return try await commitUnlocked([op] + steps, feed: feed, atomicBatch: !steps.isEmpty).ops[0]
        }
    }
    @discardableResult
    public func setCadence(_ handle: String, cadence: Cadence) async throws -> DeskOp {
        try await appendValidated(DeskOp(handle: handle, body: .setCadence(cadence: cadence)))
    }
    @discardableResult
    public func setNotify(_ handle: String, policy: NotifyPolicy) async throws -> DeskOp {
        try await appendValidated(DeskOp(handle: handle, body: .setNotify(policy: policy)))
    }
}
