import NativeAgentShared
import Darwin
import Foundation
import PersistenceCore
import NativeAgentCore
import Synchronization
// Blueprint: | `SwiftNativeDeskStore+WorkTransitions.swift` | Locked work creation, bounded reservations and idempotent receipts |
extension SwiftNativeDeskStore {
    /// Allocate aliases under the flock so concurrent creates cannot collide.
    @discardableResult
    public func createItem(
        kind: DeskKind,
        project: String,
        title: String,
        parent: String? = nil,
        summary: String? = nil,
        assignee: String? = nil,
        laneOf: String? = nil
    ) async throws -> DeskItem {
        try await createItemTransaction(
            kind: kind,
            project: project,
            title: title,
            parent: parent,
            summary: summary,
            assignee: assignee,
            laneOf: laneOf,
            reuseEquivalent: false
        ).item
    }
    /// Compare sibling intent under the allocation flock so concurrent asks cannot create duplicate owners.
    /// Terminal history leaves room for new work; explicit creation can intentionally repeat a sibling name.
    public func createOrReuseEquivalentItem(
        kind: DeskKind,
        project: String,
        title: String,
        parent: String? = nil,
        summary: String? = nil,
        assignee: String? = nil,
        laneOf: String? = nil
    ) async throws -> CreateResult {
        try await createItemTransaction(
            kind: kind,
            project: project,
            title: title,
            parent: parent,
            summary: summary,
            assignee: assignee,
            laneOf: laneOf,
            reuseEquivalent: true
        )
    }
    /// Key system findings under one flock so refiling preserves closure and person ownership.
    /// Reopening requires an explicit request.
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
            origin: .system, keyNote: note, findingKey: findingKey, refs: refs, reopenKeyed: reopen,
            refreshRefs: refreshRefs, waitingOn: waitingOn
        )
    }
    func addQueueStep(_ incoming: DeskStep, replacing: MyQueue.Entry? = nil, matchingWords: Bool = true, resumeRun: String? = nil) async throws
        -> (entry: MyQueue.Entry, change: MyQueue.Change) {
        try await SwiftNativePersistenceCore.withFileLock(opsPath) {
            let feed = try await readFeedUnlocked()
            var reduction = Reduction(base: feed.base, feed.ops)
            var state = reduction.state
            // Interrupted imports reuse job identity; pending work cannot archive before migration commits.
            if replacing == nil, let id = incoming.scheduledJobID,
               let item = state.items.first(where: { $0.step?.scheduledJobID == id }), let step = item.step {
                if !item.status.isTerminal,
                   step.words != incoming.words || step.when != incoming.when || step.rhythm != incoming.rhythm
                    || step.until != incoming.until || step.say != incoming.say || step.clockStart != incoming.clockStart
                    || step.status != incoming.status {
                    throw ToolFailureError("""
                        Scheduled intention \(id) changed before its migration committed. Reconcile its Desk step and source job before \
                        relaunching; no scheduler work was retired.
                        """, effects: .none)
                }
                return (MyQueue.Entry(item: item, step: step), .reused)
            }
            let open = MyQueue.entries(state)
            let words = Self.equivalentDeskText(incoming.words, preservingPunctuation: true)
            let same: MyQueue.Entry?
            if let replacing {
                guard let current = open.first(where: { $0.item.handle == replacing.item.handle }),
                      current.item.updatedAt == replacing.item.updatedAt else { throw MyQueue.Superseded() }
                same = current
            } else if let resumeRun {
                same = open.first { MyQueue.resumeRun(findingKey: $0.item.findingKey) == resumeRun }
            } else { same = incoming.scheduledJobID == nil && matchingWords
                ? open.first { Self.equivalentDeskText($0.step.words, preservingPunctuation: true) == words } : nil }
            var step = incoming
            step.lifeID = try DataRootLife.current(in: dataRoot)
            if let same {
                if incoming.source != nil, replacing == nil { step = same.step }
                step.promiseCaptures = incoming.promiseCaptures
                step.peers = incoming.peers
                step.elevated = incoming.elevated
                step.fileAccessCeiling = incoming.fileAccessCeiling
                step.preserveOrigin(of: same.step)
                if step.causalWait != nil, step.action != nil || step.say != nil || step.rhythm != nil {
                    throw ToolFailureError("Clear wait_for before binding a habit, fixed speech or a repeating rhythm.",
                                           argumentPath: "$.wait_for", effects: .none)
                }
                if incoming.source == nil, replacing == nil, case .userWrites? = MyQueue.When(step.when, card: step.card) {
                    step.filedAt = DeskClock.commitStamp(notBefore: feed.maxCommittedTs)
                }
                if step.when != same.step.when || step.card != same.step.card || step.rhythm != same.step.rhythm {
                    if MyQueue.isCardReleaseStatus(step.status) { step.status = nil }
                    step.filedAt = DeskClock.commitStamp(notBefore: feed.maxCommittedTs)
                } else if step.status == nil || MyQueue.isCardReleaseStatus(step.status),
                          case .afterCard(let card)? = MyQueue.when(same), MyQueue.cardIsReleased(same, card: card) {
                    step.status = MyQueue.cardReleaseStatus(card)
                }
                // The same step is a reuse whoever holds it; only a real change asks its hold.
                if step == same.step { return (same, .reused) }
                if replacing == nil, let conflict = try await runHold(same.item.handle) { throw conflict }
            } else {
                step.filedAt = DeskClock.commitStamp(notBefore: feed.maxCommittedTs)
            }
            let title = step.title(dataRoot: dataRoot)
            let handle = same?.item.handle ?? DeskClock.newHandle()
            var bodies: [DeskOpBody] = []
            if same == nil {
                let alias = try Self.nextAlias(parentHandle: nil, parentAlias: nil, base: feed.base, ops: feed.ops)
                bodies.append(.createItem(alias: alias, kind: .plan, project: MyQueue.project, title: title,
                    parent: nil, summary: nil, assignee: nil, laneOf: nil, origin: .agent, pursuit: nil,
                    findingKey: resumeRun.map { "ability.resume:" + $0 }))
                bodies.append(.setStatus(status: .todo, blockedReason: nil, waitingOn: nil,
                    progress: nil, assignee: nil, laneOf: nil))
            }
            bodies.append(.addRef(ref: DeskRef(kind: .step(step))))
            if step.action != same?.step.action {
                let note = try step.action.map { "Habit bound: " + (try $0.serialize(pretty: false)) } ?? "Habit dropped."
                bodies.append(.appendNote(text: note, author: "agent"))
            }
            if let same, same.item.title != title { bodies.append(.updateTitle(title: title, summary: nil)) }
            let ops = bodies.map { DeskOp(handle: handle, body: $0) }
            for (index, op) in ops.enumerated() {
                try Self.validateHierarchyTransition(op, in: state)
                try Self.validatePursuitInvariants(op, in: state, viaGenericPath: false)
                if index + 1 < ops.count {
                    reduction.apply(ops[index...index])
                    state = reduction.state
                }
            }
            let committed = try await commitUnlocked(ops, feed: feed)
            guard let entry = committed.state.items.first(where: { $0.handle == handle }).flatMap(MyQueue.entry) else {
                throw DeskError.unknownHandle(handle)
            }
            return (entry, same == nil ? .added : .updated)
        }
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
        keyNote: String? = nil,
        findingKey: String? = nil,
        refs: [DeskRef] = [],
        reopenKeyed: Bool = false,
        refreshRefs: Bool = false,
        waitingOn: String? = nil
    ) async throws -> CreateResult {
        guard Self.equivalentDeskText(project) != MyQueue.project else {
            throw DeskError.queueCreationRequiresQueuePath
        }
        let refs = try refs.map(beginStep)
        return try await SwiftNativePersistenceCore.withFileLock(opsPath) {
            let feed = try await readFeedUnlocked()
            var reduction = Reduction(base: feed.base, feed.ops)
            var priorState = reduction.state
            // Validate live parent state so a child cannot become orphaned under an archived parent.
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
            if reuseEquivalent,
               let existing = priorState.items.first(where: {
                   !$0.status.isTerminal
                       && $0.kind == kind
                       && $0.parent == parent
                       && $0.laneOf == laneOf
                       && Self.equivalentDeskText($0.assignee) == Self.equivalentDeskText(assignee)
                       && Self.equivalentDeskText($0.project) == Self.equivalentDeskText(project)
                       && Self.equivalentDeskText($0.title) == Self.equivalentDeskText(title)
               }) {
                return CreateResult(item: existing, reusedEquivalent: true)
            }
            let keyed = findingKey.map { key in
                priorState.items.filter { $0.project == project && $0.findingKey == key }
            } ?? []
            if !reopenKeyed, keyed.isEmpty, let findingKey,
               let archived = try await self.archivedRecords().first(where: { $0.project == project && $0.findingKey == findingKey }) {
                throw DeskError.findingArchived(handle: archived.handle)
            }
            if !reopenKeyed, let existing = keyed.first,
               existing.status.isTerminal || existing.assignee == "owner" || existing.waitingOn == "owner" {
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
                // Only changed fields append an op, keeping refile observers quiet.
                if nextTitle != nil || nextSummary != nil || nextRefs != nil {
                    bodies.append(.updateTitle(title: nextTitle, summary: nextSummary, refs: nextRefs))
                }
                guard !bodies.isEmpty else { return CreateResult(item: existing, reusedEquivalent: true) }
                let ops = bodies.map { DeskOp(handle: existing.handle, body: $0) }
                for (index, op) in ops.enumerated() {
                    try Self.validateHierarchyTransition(op, in: priorState)
                    if index + 1 < ops.count {
                        reduction.apply(ops[index...index])
                        priorState = reduction.state
                    }
                }
                let committed = try await commitUnlocked(ops, feed: feed)
                guard let item = committed.state.items.first(where: { $0.handle == existing.handle }) else {
                    throw DeskError.unknownHandle(existing.handle)
                }
                return CreateResult(item: item, reusedEquivalent: true)
            }
            let alias = try Self.nextAlias(parentHandle: parent, parentAlias: parentAlias, base: feed.base, ops: feed.ops)
            let handle = DeskClock.newHandle()
            // Dedicated creation paths own pursuit evidence, queue provenance and system origin.
            let create = DeskOp(handle: handle, body: .createItem(
                alias: alias, kind: kind, project: project, title: title, parent: parent, summary: summary,
                assignee: assignee, laneOf: laneOf,
                origin: origin, pursuit: nil, findingKey: findingKey
            ))
            try Self.validateHierarchyTransition(create, in: priorState)
            try Self.validatePursuitInvariants(create, in: priorState, viaGenericPath: true)
            var ops = [create]
            if let waitingOn,
               let created = Self.compact(base: feed.base, feed.ops + ops).items.first(where: { $0.handle == handle }) {
                ops.append(DeskOp(handle: handle,
                    body: .setStatus(status: created.status, blockedReason: nil, waitingOn: waitingOn,
                        progress: nil, assignee: assignee, laneOf: laneOf)))
            }
            if let keyNote { ops.append(DeskOp(handle: handle, body: .appendNote(text: keyNote))) }
            ops += refs.map { DeskOp(handle: handle, body: .addRef(ref: $0)) }
            let committed = try await commitUnlocked(ops, feed: feed)
            guard let created = committed.state.items.first(where: { $0.handle == handle }) else {
                throw DeskError.unknownHandle(handle)
            }
            return CreateResult(item: created, reusedEquivalent: false)
        }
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
    /// Validate pursuit evidence and capacity under the same flock as creation.
    @discardableResult
    public func openPursuit(
        project: String,
        title: String,
        pursuit: Pursuit,
        summary: String? = nil,
        notify: NotifyPolicy = NotifyPolicy()
    ) async throws -> DeskItem {
        return try await SwiftNativePersistenceCore.withFileLock(opsPath) {
            let feed = try await readFeedUnlocked()
            let alias = try Self.nextAlias(parentHandle: nil, parentAlias: nil, base: feed.base, ops: feed.ops)
            let handle = DeskClock.newHandle()
            let op = DeskOp(
                handle: handle,
                body: .openPursuit(
                    alias: alias, project: project, title: title,
                    summary: summary, pursuit: pursuit, notify: notify
                )
            )
            let state = Self.compact(base: feed.base, feed.ops)
            try Self.validateHierarchyTransition(op, in: state)
            try Self.validatePursuitInvariants(op, in: state, viaGenericPath: false)
            let after = try await commitUnlocked([op], feed: feed).state
            guard let created = after.items.first(where: { $0.handle == handle }) else {
                throw DeskError.unknownHandle(handle)
            }
            return created
        }
    }
    /// Select receipt or note by item kind under one lock; failure cannot select another tool.
    @discardableResult
    public func appendWorkReceipt(_ handle: String, receipt: String) async throws -> DeskOp {
        try await SwiftNativePersistenceCore.withFileLock(opsPath) {
            let feed = try await readFeedUnlocked()
            let state = Self.compact(base: feed.base, feed.ops)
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
    @discardableResult
    public func setStatus(
        _ handle: String,
        status: DeskStatus,
        blockedReason: String? = nil,
        waitingOn: String? = nil,
        progress: DeskProgress? = nil,
        assignee: String? = nil,
        laneOf: String? = nil
    ) async throws -> DeskOp {
        func normalized(_ value: String?, field: String) throws -> String? {
            guard let value else { return nil }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw DeskError.liveActivityMetadataEmpty(field: field)
            }
            return trimmed
        }
        let normalizedAssignee = try normalized(assignee, field: "assignee")
        let normalizedLaneOf = try normalized(laneOf, field: "laneOf")
        return try await appendValidated(DeskOp(
            handle: handle,
            body: .setStatus(
                status: status,
                blockedReason: blockedReason,
                waitingOn: waitingOn,
                progress: progress,
                assignee: normalizedAssignee,
                laneOf: normalizedLaneOf
            )
        ))
    }
    @discardableResult
    public func updateTitle(_ handle: String, title: String? = nil, summary: String? = nil) async throws -> DeskOp {
        try await appendValidated(DeskOp(handle: handle, body: .updateTitle(title: title, summary: summary)))
    }
    @discardableResult
    public func addRef(_ handle: String, ref: DeskRef) async throws -> DeskOp {
        try await appendValidated(DeskOp(handle: handle, body: .addRef(ref: beginStep(ref))))
    }
    /// Attach a captured promise and its title while the caller holds the ops flock.
    func attachCapturedStepUnlocked(_ incoming: DeskStep, to handle: String) async throws {
        let feed = try await readFeedUnlocked()
        let state = Self.compact(base: feed.base, feed.ops)
        guard let item = state.items.first(where: { $0.handle == handle }) else {
            throw DeskError.unknownHandle(handle)
        }
        var step = incoming
        step.filedAt = DeskClock.commitStamp(notBefore: item.updatedAt)
        let title = step.title(dataRoot: dataRoot)
        var ops: [DeskOp] = []
        if item.title != title {
            ops.append(DeskOp(handle: handle, body: .updateTitle(title: title, summary: nil)))
        }
        let ref = try beginStep(DeskRef(kind: .step(step)))
        ops.append(DeskOp(handle: handle, body: .addRef(ref: ref)))
        for op in ops {
            try Self.validateHierarchyTransition(op, in: state)
            try Self.validatePursuitInvariants(op, in: state, viaGenericPath: false)
        }
        try await commitUnlocked(ops, feed: feed)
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
    /// Settle waits under the flock so earlier closes or new blockers win.
    /// Keep an already recorded note, and leave invalid hierarchy for explicit repair.
    @discardableResult
    public func settleWaits(
        _ settlement: @escaping @Sendable (DeskItem) -> (note: String, status: DeskStatus, blockedReason: String?)?
    ) async throws -> [DeskOp] {
        let state = try await liveState()
        guard state.items.contains(where: { !$0.status.isTerminal && settlement($0) != nil }) else { return [] }
        return try await SwiftNativePersistenceCore.withFileLock(opsPath) {
            let feed = try await readFeedUnlocked()
            var reduction = Reduction(base: feed.base, feed.ops)
            var state = reduction.state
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
    /// Check and append markers under one flock so concurrent wakes cannot duplicate receipts.
    /// Bound deduplication to the delivery snapshot so later occurrences retain their own note.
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
        return try await SwiftNativePersistenceCore.withFileLock(opsPath) {
            let feed = try await readFeedUnlocked()
            let state = Self.compact(base: feed.base, feed.ops)
            guard let item = state.items.first(where: { $0.handle == handle }) else {
                throw DeskError.unknownHandle(handle)
            }
            guard !item.notes.contains(where: { note in
                if let carriedOccurrence {
                    guard note.author == author, note.text == normalizedText else { return false }
                    if let recorded = note.carriedOccurrence { return recorded == carriedOccurrence }
                }
                guard note.text.hasPrefix(normalizedMarker) else { return false }
                // Identical daily content is a new occurrence; only notes after this snapshot can settle it.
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
    /// Commit veto, terminal state and rationale in one op so relaunch cannot expose a partial decision.
    /// Completed vetoes remain durable no-ops.
    @discardableResult
    public func vetoPursuit(_ handle: String, note: String) async throws -> DeskOp? {
        let rationale = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rationale.isEmpty else {
            throw DeskError.pursuitFieldMissing(reason: "veto rationale is empty")
        }
        return try await SwiftNativePersistenceCore.withFileLock(opsPath) {
            let feed = try await readFeedUnlocked()
            let state = Self.compact(base: feed.base, feed.ops)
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
            return try await commitUnlocked([op], feed: feed).ops[0]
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
