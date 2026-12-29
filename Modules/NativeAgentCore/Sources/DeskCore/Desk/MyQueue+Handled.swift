import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `MyQueue+Handled.swift` | Keep on a piece of work the reach of what woke it, the wait its accepted moment answered, the revision its turn handled and how its round ended; a silent round waits on its evidence without asking the user or ending the work |

extension MyQueue {
    package static func narrow(_ handle: String, peers: [String], elevated: [String], access: ICloudChatFileAccessPolicy.Ceiling,
                               store: DeskStore) async throws -> DeskItem? {
        try await DurableFiles.withFileLock(store.opsPath) {
            let held = try await store.readHeldUnlocked()
            guard let item = held.now.items.first(where: { $0.handle == handle }), !item.status.isTerminal else { return nil }
            let untrusted = { (sources: [String]) in sources.filter { !CapabilityLifecycle.ownerTrusts(store.dataRoot, $0) } }
            let before = item.step ?? DeskStep(words: "", when: When.ownTurn.stored, origin: "self")
            var step = before
            step.narrow(peers: untrusted(peers), elevated: untrusted(elevated), access: access)
            guard step != before else { return item }
            if item.step == nil { step.lifeID = try DataRootLife.current(in: store.dataRoot) }
            let op = DeskOp(handle: handle, body: .addRef(ref: DeskRef(kind: .step(step))))
            try DeskStore.validatePursuitInvariants(op, in: held.now, viaGenericPath: false)
            return try await store.commitUnlocked([op], feed: held.feed).state.items.first { $0.handle == handle }
        }
    }

    package static func handled(_ handle: String, moments: [Experience], by turn: String?, admitted: String?, round: DeskRound? = nil,
                                store: DeskStore) async throws -> Bool {
        try await DurableFiles.withFileLock(store.opsPath) {
            let held = try await store.readHeldUnlocked()
            guard let item = held.now.items.first(where: { $0.handle == handle }) else { return false }
            let last = held.feed.reduction.writers[handle]
            guard !item.status.isTerminal else {
                if item.isPursuit, let round, let turn, item.pursuit?.closedBy == turn, !item.endedInOwnRound {
                    try await store.commitUnlocked([DeskOp(handle: handle, body: .markHandled(through: nil, round: round))], feed: held.feed)
                }
                return false
            }
            let ended = item.takesRounds || round?.quietTurn != nil || item.round?.quietTurn != nil ? round : nil
            let outcome = ended?.ended(at: "", after: item.round).outcome
            var ops: [DeskOp] = []
            if var step = item.step, let wait = step.causalWait {
                let prefix = causalPrefix(handle, wait)
                let arrival = moments.first { $0.happening?.kind == .moment && $0.happening?.once.hasPrefix(prefix) == true }
                if outcome == .stopped || wait.trigger.arrivesOnce && arrival != nil {
                    let declared = step.declaredWait != nil
                    step.declaredWait = nil
                    if outcome != .stopped, step.ends != .once, step.userRow?.userMessage == true {
                        guard let arrival, let source = arrival.cause.last else { throw CocoaError(.fileReadCorruptFile) }
                        if declared {
                            step.filedAt = arrival.at
                        } else {
                            let position = try ExperienceStore.at(store.dataRoot).heardPosition(source)
                            step.filedAt = position.at
                            step.filedRow = position.row
                        }
                    } else {
                        step.causalWait = nil
                    }
                    ops.append(DeskOp(handle: handle, body: .addRef(ref: DeskRef(kind: .step(step)))))
                }
            }
            var revised = false
            if let admitted {
                revised = item.updatedAt != admitted && last.map { $0.turn != turn } == true
                ops.append(DeskOp(handle: handle, body: .markHandled(through: revised ? admitted : nil, round: ended)))
            } else if !ops.isEmpty || ended != nil || turn != nil && last?.turn == turn {
                ops.append(DeskOp(handle: handle, body: .markHandled(through: nil, round: ended)))
            }
            if [.made, .behind].contains(outcome), item.asksAboutAim {
                ops.append(DeskOp(handle: handle, body: .setStatus(status: .todo, blockedReason: nil, waitingOn: nil,
                    progress: nil, assignee: nil, laneOf: nil)))
            }
            guard !ops.isEmpty else { return revised }
            for op in ops { try DeskStore.validatePursuitInvariants(op, in: held.now, viaGenericPath: false) }
            var reduction = held.feed.reduction
            reduction.apply(ops[...])
            let state = store.inCurrentLife(reduction.state, life: try DataRootLife.current(in: store.dataRoot))
            let after = state.items.first { $0.handle == handle }
            if outcome == .nothing, ended?.quietTurn == nil, !revised, let after, after.step?.owedToPerson == true, isAgents(after, in: state, dataRoot: store.dataRoot),
               let question = after.aimQuestion(in: store.dataRoot) {
                let ask = DeskOp(handle: handle, body: .setStatus(status: .blocked, blockedReason: question, waitingOn: "owner",
                    progress: nil, assignee: nil, laneOf: nil))
                try DeskStore.validateHierarchyTransition(ask, in: state)
                ops.append(ask)
            }
            let dry = !revised && ended.map(item.runsDry) == true && after.map { isAgents($0, in: state, dataRoot: store.dataRoot) } == true
            if dry {
                var close = DeskOp(handle: handle, body: .closeItem(outcomeSummary: DeskItem.ranDry, status: .canceled))
                close.turn = turn
                try DeskStore.validateHierarchyTransition(close, in: held.now)
                ops.insert(close, at: 0)
            }
            try await store.commitUnlocked(ops, feed: held.feed)
            return revised || after?.goesOn == true
        }
    }

    private static func isAgents(_ item: DeskItem, in state: DeskState, dataRoot: URL) -> Bool {
        let now = Date()
        switch DeskNextMove(item, in: state, plan: DeskSequencing.compute(state, now: now).byHandle[item.handle], dataRoot: dataRoot, at: now) {
        case .agent: return true
        case .event(.moment(.at(let date))): return date <= now
        default: return false
        }
    }
}
