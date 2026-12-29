import NativeAgentShared
import Darwin
import Foundation
import PersistenceCore
import NativeAgentCore
import Synchronization
// Blueprint: | `DeskStore+WorkTransitions.swift` | File board and system work, change status and record receipts |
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
            let held = try await readHeldUnlocked(), feed = held.feed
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
                    return try await reuseItem(existing, unique: matches.count == 1, agentName: agentName, assignee: assignee,
                        title: title, project: project, note: note, deferUntil: deferUntil, held: held)
                }
            }
            let keyed = findingKey.map { key in
                priorState.items.filter { $0.project == project && $0.findingKey == key }
            } ?? []
            if !reopenKeyed, keyed.isEmpty, let findingKey {
                let archive = await self.archiveReading()
                if let archived = archive.records.first(where: { $0.project == project && $0.findingKey == findingKey }) {
                    throw DeskError.findingArchived(handle: archived.handle)
                }
                if let issue = archive.issue { throw PersistenceCoreError.ioFailure(issue) }
            }
            if !reopenKeyed, let existing = keyed.first,
               existing.status.isTerminal || DeskNextMove.party(existing, dataRoot: dataRoot) == .owner {
                return try CreateResult(existing.handle, reusedEquivalent: true, state: held.now, root: dataRoot)
            }
            if let existing = keyed.first(where: { !$0.status.isTerminal }) ?? keyed.first {
                return try await refreshSystemItem(existing, title: title, summary: summary, refs: refs, refreshRefs: refreshRefs, held: held)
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
            let committed = try await commitUnlocked(ops, feed: feed)
            return try CreateResult(handle, reusedEquivalent: false, state: committed.state, root: dataRoot, committed: committed.ops)
        }
    }
    private func reuseItem(_ existing: DeskItem, unique: Bool, agentName: String, assignee: String?, title: String, project: String,
                           note: (text: String, author: String)?, deferUntil: String?, held: DeskHeld.Value) async throws -> CreateResult {
        let feed = held.feed, priorState = held.feed.state
        var ops: [DeskOp] = []
        if note != nil || deferUntil != nil {
            let assigned = Self.agentIdentity(existing.assignee, agent: agentName) ?? ""
            guard unique, assigned.caseInsensitiveCompare(assignee ?? "") == .orderedSame,
                  existing.title.caseInsensitiveCompare(title) == .orderedSame,
                  existing.project.caseInsensitiveCompare(project) == .orderedSame else {
                let action = deferUntil == nil ? "desk.note" : "desk.defer"
                throw ToolFailureError("I found similar work. Use \(action) with the exact number or allow_duplicate for new work.",
                    argumentPath: "$.title", effects: .none, code: "invalid_input")
            }
        }
        if let note {
            if existing.notes.last?.text != note.text || existing.notes.last?.author != note.author {
                let op = DeskOp(handle: existing.handle, body: .appendNote(text: note.text, author: note.author))
                try Self.validateHierarchyTransition(op, in: priorState)
                try Self.validatePursuitInvariants(op, in: priorState, viaGenericPath: false)
                ops.append(op)
            }
        }
        if let deferUntil { ops.append(try Self.deferOp(existing.handle, until: deferUntil)) }
        guard !ops.isEmpty else { return try CreateResult(existing.handle, reusedEquivalent: true, state: held.now, root: dataRoot) }
        try checkHoldsUnlocked([existing], in: priorState)
        let committed = try await commitUnlocked(ops, feed: feed)
        return try CreateResult(existing.handle, reusedEquivalent: true, state: committed.state, root: dataRoot, committed: committed.ops)
    }

    private func refreshSystemItem(_ existing: DeskItem, title: String, summary: String?, refs: [DeskRef], refreshRefs: Bool,
                                   held: DeskHeld.Value) async throws -> CreateResult {
        let feed = held.feed, priorState = held.feed.state
        var reduction = feed.reduction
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
            return try CreateResult(existing.handle, reusedEquivalent: true, state: held.now, root: dataRoot)
        }
        try checkHoldsUnlocked([existing], in: priorState)
        let committed = try await commitUnlocked(updates, feed: feed)
        return try CreateResult(existing.handle, reusedEquivalent: true, state: committed.state, root: dataRoot, committed: committed.ops)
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
    public func appendWorkReceipt(_ handle: String, receipt: String) async throws -> Edit {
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
            return try await commitEdit([op], feed: feed)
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
    ) async throws -> Edit {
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
    public func updateTitle(_ handle: String, title: String? = nil, summary: String? = nil) async throws -> Edit {
        try await appendValidated(DeskOp(handle: handle, body: .updateTitle(title: title, summary: summary)))
    }
    @discardableResult
    public func addRef(_ handle: String, ref: DeskRef) async throws -> Edit {
        try await appendValidated(DeskOp(handle: handle, body: .addRef(ref: beginStep(ref))))
    }
    func attachCapturedStepUnlocked(_ incoming: DeskStep, to expected: DeskItem, addition: String?, handingBack: Bool, echo: Bool) async throws {
        let handle = expected.handle
        let feed = try await readFeedUnlocked()
        let state = feed.state
        guard let item = state.items.first(where: { $0.handle == handle }),
              item.updatedAt == expected.updatedAt else { throw MyQueue.Superseded() }
        try checkHoldsUnlocked([item], in: state)
        var step = incoming
        step.filedAt = incoming.filedAt ?? DeskClock.commitStamp(notBefore: item.updatedAt)
        let title = step.title(dataRoot: dataRoot)
        var ops: [DeskOp] = []
        if item.title != title, title == step.withheldTitle {
            ops.append(DeskOp(handle: handle, body: .updateTitle(title: title, summary: nil)))
        }
        if let addition { ops.append(DeskOp(handle: handle, body: .appendNote(text: addition, author: "agent"))) }
        if handingBack { ops.append(DeskOp(handle: handle, body: item.handBack)) }
        let ref = try beginStep(DeskRef(kind: .step(step)))
        ops.append(DeskOp(handle: handle, body: .addRef(ref: ref)))
        if echo { ops.append(DeskOp(handle: handle, body: .markHandled(through: nil))) }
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
        try await appendValidated(DeskOp(handle: handle, body: .appendNote(text: text, author: author))).op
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
            return try await commitUnlocked([op] + steps, feed: feed).ops[0]
        }
    }
    @discardableResult
    public func setCadence(_ handle: String, cadence: Cadence) async throws -> Edit {
        try await appendValidated(DeskOp(handle: handle, body: .setCadence(cadence: cadence)))
    }
    @discardableResult
    public func setNotify(_ handle: String, policy: NotifyPolicy) async throws -> Edit {
        try await appendValidated(DeskOp(handle: handle, body: .setNotify(policy: policy)))
    }
}
