import NativeAgentShared
import Darwin
import Foundation
import PersistenceCore
import NativeAgentCore
import Synchronization
// Blueprint: | `DeskStore+DependencyTransitions.swift` | Dependencies, hierarchy settlement and locked revalidation |
extension DeskStore {
    package func takeBack(_ seen: DeskItem, directed: Date?, note: String?, peers: [String], fileAccess: ICloudChatFileAccessPolicy.Ceiling)
        async throws -> (move: DeskNextMove, ops: [DeskOp]) {
        let handle = seen.handle
        return try await DurableFiles.withFileLock(opsPath) {
            let feed = try await readFeedUnlocked()
            let state = try await now
            guard let item = state.items.first(where: { $0.handle == handle }), !item.status.isTerminal,
                  item.step?.canRun != false else {
                throw ToolFailureError("Hand back an open item. Reconcile a stopped or unreadable step first.", effects: .none)
            }
            guard !item.isStopped || item.handsBack(directed: directed) else {
                throw ToolFailureError("The user stopped this\(directed == nil ? "" : " after what they said here"), and only their word since sets it going again. "
                    + "It stays stopped.", effects: .none, code: "stopped_by_user", status: .refused)
            }
            guard item.stands(as: seen) else {
                throw ToolFailureError("This changed while it was being handed back, so it was left as it is now. Read it again first.",
                                       effects: .none, code: "work_changed", status: .refused)
            }
            if let conflict = try await runHold(handle) { throw conflict }
            var bodies = item.rests ? [item.handBack] : []
            if var step = item.step, step.action == nil, step.say == nil, step.rhythm == nil {
                step.causalWait = nil
                if MyQueue.When(step.when, card: step.card)?.card == nil {
                    step.when = MyQueue.When.ownTurn.stored
                    step.sourceTime = nil
                    step.clockStart = nil
                }
                if step != item.step {
                    step.peers = Array(Set(step.peers + peers)).sorted()
                    step.fileAccessCeiling = step.fileAccessCeiling.map { $0.intersecting(fileAccess) } ?? fileAccess
                    step.filedAt = DeskClock.commitStamp(notBefore: feed.maxCommittedTs)
                    bodies.append(.addRef(ref: DeskRef(kind: .step(step))))
                }
            }
            bodies.append(.setStatus(status: .next, blockedReason: nil, waitingOn: nil, progress: nil,
                                     assignee: item.assignee.trimmedNonEmpty == nil ? nil : "agent", laneOf: nil))
            if let note { bodies.append(.appendNote(text: note, author: "agent")) }
            let ops = bodies.map { DeskOp(handle: handle, body: $0) }
            for op in ops {
                try Self.validateHierarchyTransition(op, in: state)
                try Self.validatePursuitInvariants(op, in: state, viaGenericPath: false)
            }
            let committed = try await commitUnlocked(ops, feed: feed, atomicBatch: ops.count > 1)
            guard let saved = committed.state.items.first(where: { $0.handle == handle }) else { throw DeskError.unknownHandle(handle) }
            let plan = DeskSequencing.compute(committed.state).byHandle[handle]
            return (DeskNextMove(saved, in: committed.state, plan: plan, dataRoot: dataRoot), committed.ops)
        }
    }

    private static func sameInstant(_ recorded: String, _ expected: String) -> Bool {
        guard let recorded = NativeTimestampFormat.parseISO8601FractionalFirst(recorded),
              let expected = NativeTimestampFormat.parseISO8601FractionalFirst(expected) else { return false }
        return recorded == expected
    }

    @discardableResult
    public func setBlockedOn(_ handle: String, blockers: [String], waiting: Bool = false, note: String? = nil) async throws -> [DeskOp] {
        try await DurableFiles.withFileLock(opsPath) {
            let feed = try await readFeedUnlocked()
            let state = feed.state
            guard let item = state.items.first(where: { $0.handle == handle }) else {
                throw DeskError.unknownHandle(handle)
            }
            let proposed = Self.normalizeBlockers(blockers)
            try Self.validateBlockedOn(handle: handle, proposed: proposed, in: state)
            var bodies: [DeskOpBody] = [.setBlockedOn(handles: proposed)]
            if waiting {
                bodies.append(.setStatus(status: item.status == .blocked ? .next : item.status,
                    blockedReason: nil, waitingOn: nil, progress: item.progress, assignee: item.assignee, laneOf: item.laneOf))
            }
            if let note { bodies.append(.appendNote(text: note, author: "agent")) }
            let ops = bodies.map { DeskOp(handle: handle, body: $0) }
            return try await commitUnlocked(ops, feed: feed).ops
        }
    }
    @discardableResult
    public func setDeferUntil(_ handle: String, until: String?) async throws -> DeskOp {
        try await DurableFiles.withFileLock(opsPath) {
            let feed = try await readFeedUnlocked()
            let state = feed.state
            guard state.items.contains(where: { $0.handle == handle }) else {
                throw DeskError.unknownHandle(handle)
            }
            let op = try Self.deferOp(handle, until: until)
            return try await commitUnlocked([op], feed: feed).ops[0]
        }
    }
    static func normalizeBlockers(_ raw: [String]) -> [String] {
        var seen: Set<String> = []
        var out: [String] = []
        for candidate in raw {
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
            out.append(trimmed)
        }
        return out
    }
    @discardableResult
    public func releaseBlockers(_ handle: String, settled: [String: String], author: String) async throws -> Bool {
        try await DurableFiles.withFileLock(opsPath) {
            let feed = try await readFeedUnlocked()
            let state = feed.state
            guard let item = state.items.first(where: { $0.handle == handle }) else { return false }
            let removed = item.blockedOn.filter { settled[$0] != nil }
            guard !removed.isEmpty else { return false }
            let note = removed.compactMap { settled[$0] }.map { "Released: \($0)." }.joined(separator: " ")
            let ops = [
                DeskOp(handle: handle, body: .setBlockedOn(handles: item.blockedOn.filter { settled[$0] == nil })),
                DeskOp(handle: handle, body: .appendNote(text: note, author: author)),
            ]
            try await commitUnlocked(ops, feed: feed)
            return true
        }
    }
    static func validateBlockedOn(handle: String, proposed: [String], in state: DeskState) throws {
        let liveHandles = Set(state.items.map(\.handle))
        for blocker in proposed {
            if blocker.hasPrefix("exp:"), blocker.count > 4 { continue }
            if blocker == handle { throw DeskError.blockedOnSelf(handle: handle) }
            guard liveHandles.contains(blocker) else {
                throw DeskError.blockedOnUnknown(handle: handle, blocker: blocker)
            }
        }
        var edges: [String: [String]] = [:]
        for item in state.items { edges[item.handle] = item.blockedOn.filter { !$0.hasPrefix("exp:") } }
        edges[handle] = proposed.filter { !$0.hasPrefix("exp:") }
        for item in state.items where !item.status.isTerminal {
            if let parent = item.parent { edges[parent, default: []].append(item.handle) }
        }
        for start in proposed where !start.hasPrefix("exp:") {
            var seen: Set<String> = []
            var path: [String] = []
            func reachesTarget(_ node: String, depth: Int) -> Bool {
                guard depth <= deskMaxGraphDepth else { return false }
                if node == handle {
                    path.append(node)
                    return true
                }
                guard seen.insert(node).inserted else { return false }
                path.append(node)
                for next in edges[node] ?? [] where reachesTarget(next, depth: depth + 1) {
                    return true
                }
                path.removeLast()
                return false
            }
            if reachesTarget(start, depth: 0) {
                throw DeskError.blockedOnCycle(handle: handle, handles: [handle] + path)
            }
        }
    }
    @discardableResult
    public func closeItem(_ handle: String, outcomeSummary: String, canceled: Bool = false, chosenRead: DeskThing? = nil, sources: [String] = []) async throws -> DeskOp {
        guard let result = try await finishItem(handle, expectedUpdatedAt: nil, outcomeSummary: outcomeSummary, canceled: canceled,
                                                chosenRead: chosenRead, sources: sources) else {
            throw MyQueue.Superseded()
        }
        try result.settlement.get()
        return result.op
    }
    package enum SubtreeClosure: Sendable {
        case closed(aliases: [String], ops: [DeskOp]), already(DeskStatus), changed
    }

    package func closeSubtree(_ handle: String, expectedUpdatedAt: String?, outcome: String, canceled: Bool,
                               telling: [String: DeskSight] = [:], sources: [String]) async throws -> SubtreeClosure {
        try await DurableFiles.withFileLock(opsPath) {
            let feed = try await readFeedUnlocked()
            var reduction = feed.reduction
            let state = feed.state
            guard let root = state.items.first(where: { $0.handle == handle }) else { throw DeskError.unknownHandle(handle) }
            if let expectedUpdatedAt, root.status.isTerminal || !Self.sameInstant(root.updatedAt, expectedUpdatedAt) { return .changed }
            let children = Self.descendants(of: handle, in: state).reversed().filter { !$0.status.isTerminal }
            if root.status.isTerminal {
                guard let child = children.first else { return .already(root.status) }
                throw DeskError.terminalStatusRefusedNonTerminalChild(handle: handle, childHandle: child.handle)
            }
            let closing = children + [root]
            let conflict = try editHoldsUnlocked(in: state) { holds -> DeskHoldConflict? in
                for item in closing {
                    if let hold = holds[item.handle] { return DeskHoldConflict(holder: hold, subject: "desk." + item.alias) }
                }
                return nil
            }
            if let conflict { throw conflict }
            var ops: [DeskOp] = []
            for item in closing {
                let summary = [item.handle == handle ? outcome : item.summary?.trimmedNonEmpty ?? "closed with " + root.alias, telling[item.handle]?.words]
                    .compactMap { $0 }.joined(separator: " ")
                var op = DeskOp(handle: item.handle, body: .closeItem(outcomeSummary: summary, status: canceled ? .canceled : .done))
                op.chosenRead = telling[item.handle]?.read
                if item.laneOf != nil { op.endingSources = sources }
                let staged = ops.isEmpty ? state : reduction.state
                try Self.validateHierarchyTransition(op, in: staged)
                try Self.validatePursuitInvariants(op, in: staged, viaGenericPath: false)
                reduction.apply([op])
                ops.append(op)
            }
            let committed: [DeskOp]
            do {
                let result = try await MyQueue.finish(ops, items: closing, feed: feed, store: self, atomicBatch: true)
                try result.settlement.get()
                committed = result.ops
            }
            catch is CancellationError { throw CancellationError() }
            catch let error as DeskError { throw error }
            catch let error as ToolFailureError { throw error }
            catch {
                throw ToolFailureError("Desk could not confirm the subtree close: \(error.localizedDescription)",
                    effects: .unknown, instruction: "Read the Desk before another close.", recovery: .reconcile)
            }
            return .closed(aliases: [root.alias] + children.map(\.alias), ops: committed)
        }
    }
    @discardableResult
    public func closeItemIfUnchanged(_ handle: String, expectedUpdatedAt: String, outcomeSummary: String, canceled: Bool = false,
                                     chosenRead: DeskThing? = nil, sources: [String] = []) async throws -> DeskOp? {
        guard let result = try await finishItem(handle, expectedUpdatedAt: expectedUpdatedAt, outcomeSummary: outcomeSummary,
                                               canceled: canceled, chosenRead: chosenRead, sources: sources) else { return nil }
        try result.settlement.get()
        return result.op
    }

    func finishItem(_ handle: String, expectedUpdatedAt: String?, outcomeSummary: String, canceled: Bool, chosenRead: DeskThing? = nil, sources: [String])
        async throws -> (op: DeskOp, finishedHabit: Bool, settlement: Result<Void, any Error>)? {
        try await DurableFiles.withFileLock(opsPath) {
            let feed = try await readFeedUnlocked()
            let state = feed.state
            guard let item = state.items.first(where: { $0.handle == handle }) else {
                throw DeskError.unknownHandle(handle)
            }
            if let expectedUpdatedAt, item.status.isTerminal || !Self.sameInstant(item.updatedAt, expectedUpdatedAt) { return nil }
            let status: DeskStatus = canceled ? .canceled : .done
            var op = DeskOp(handle: handle, body: .closeItem(outcomeSummary: outcomeSummary, status: status))
            op.chosenRead = chosenRead
            if item.laneOf != nil { op.endingSources = sources }
            try Self.validateHierarchyTransition(op, in: state)
            try Self.validatePursuitInvariants(op, in: state, viaGenericPath: false)
            let result = try await MyQueue.finish([op], items: [item], feed: feed, store: self)
            return (result.ops[0], result.finishedHabit, result.settlement)
        }
    }
    @discardableResult
    public func reconcileTerminalParentsWithNonTerminalDescendants(didAppend: @escaping @Sendable () -> Void = {}) async throws -> [DeskOp] {
        try await DurableFiles.withFileLock(opsPath) {
            let feed = try await readFeedUnlocked()
            var reduction = feed.reduction
            var state = feed.state
            let candidates = Self.terminalParentsWithNonTerminalDescendants(in: state)
            guard !candidates.isEmpty else { return [] }
            let lastNonTerminal = feed.reduction.lastNonTerminal
            var repairs: [DeskOp] = []
            for candidate in candidates {
                guard let live = state.items.first(where: { $0.handle == candidate.handle }),
                      live.status.isTerminal,
                      Self.descendants(of: live.handle, in: state).contains(where: { !$0.status.isTerminal }) else {
                    continue
                }
                let prior = lastNonTerminal[live.handle]
                    ?? DeskNonTerminalRecord(status: .watch, blockedReason: nil, waitingOn: nil)
                let repair = DeskOp(
                    handle: live.handle,
                    body: .setStatus(
                        status: prior.status,
                        blockedReason: prior.blockedReason,
                        waitingOn: prior.waitingOn,
                        progress: nil,
                        assignee: nil,
                        laneOf: nil
                    )
                )
                try Self.validateHierarchyTransition(repair, in: state)
                try Self.validatePursuitInvariants(repair, in: state, viaGenericPath: false)
                repairs.append(repair)
                reduction.apply([repair])
                state = reduction.state
            }
            guard !repairs.isEmpty else { return [] }
            return try await commitUnlocked(repairs, feed: feed, didAppend: didAppend).ops
        }
    }
    @discardableResult
    public func markNotified(_ handle: String, at: String = DeskClock.nowISO()) async throws -> DeskOp {
        try await appendValidated(DeskOp(handle: handle, body: .markNotified(at: at)))
    }
    @discardableResult
    public func markNotifiedIfUnchanged(_ handle: String, expectedUpdatedAt: String) async throws -> Bool {
        try await DurableFiles.withFileLock(opsPath) {
            let feed = try await readFeedUnlocked()
            let state = feed.state
            guard let item = state.items.first(where: { $0.handle == handle }),
                  item.updatedAt == expectedUpdatedAt else { return false }
            let stamp = DeskClock.commitStamp(notBefore: feed.maxCommittedTs)
            try await commitUnlocked(
                [DeskOp(handle: handle, body: .markNotified(at: stamp))],
                feed: feed
            )
            return true
        }
    }
}
