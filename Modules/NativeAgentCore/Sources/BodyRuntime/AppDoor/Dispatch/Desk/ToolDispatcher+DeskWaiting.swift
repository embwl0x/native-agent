import NativeAgentShared
import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import SenseCore
import MacNerves
import MindCore
// Blueprint: | `ToolDispatcher+DeskWaiting.swift` | Hand work back or wait for a party, cause, dependency or date |

extension ToolDispatcher {
    private static func deskWait(on: JSONValue, store: DeskStore, turn: Turn) async throws -> DeskStep.CausalWait {
        guard let wait = try await DeskWaitReading.moment([("on", on)], now: Date(), store: store, turn: turn).wait else {
            throw DeskWaitReading.refusal("on")
        }
        return wait
    }

    static func checkDeskWait(_ on: JSONValue, item: String?, dataRoot: URL, turn: Turn) async throws -> String? {
        if let party = on.stringValue?.trimmedNonEmpty,
           party.lowercased() == "agent" || OwnerAttentionPolicy.canonicalWaitingOn(party, dataRoot: dataRoot) == "owner" { return nil }
        let store = DeskStore(dataRoot: dataRoot), state = try await store.liveState()
        let named = try item.map { try state.matching($0, field: "handle") } ?? []
        let wait = try await deskWait(on: on, store: store, turn: turn)
        try await MyQueue.checkCausalWait(wait, on: named.count == 1 ? named[0].handle : item ?? "", fileAccess: turn.fileAccessCeiling,
                                          turn: turn.id, store: store)
        return wait.trigger.words
    }

    func impl_desk_wait(invocation: ChatToolInvocation, turn: Turn, surface: String, input: DeskWaitArgs, state: DeskState) async throws -> JSONValue {
        let handle = try deskString(input.handle, "handle")
        let store = deskStore()
        let note = input.note.trimmedNonEmpty
        guard let current = state.items.first(where: { $0.handle == handle }), !current.status.isTerminal else {
            throw deskInvalid("handle", reason: "Name an open Desk item or queue step.")
        }
        if case .string(let raw) = input.on, let party = raw.trimmedNonEmpty {
            if party.lowercased() == "agent" {
                let byTap = if case .tap? = turn.personAct?.by { true } else { false }
                let directed: Date? = await byTap ? turn.startedAt : turn.originPrincipal == "person" ? turn.personsAsk?()?.at ?? turn.startedAt : nil
                let steer = PeerDataTaint.carried(turn: turn, surface: surface)
                let saved = try await store.takeBack(current, directed: directed, note: note, peers: steer.sources, fileAccess: turn.fileAccessCeiling)
                let move = saved.move
                return try deskCommitted(saved.ops, DeskReceipt(handle: handle, confirmation: "Handed back to me · " + move.condition,
                    nextMove: move.who, when: move.condition))
            }
            if OwnerAttentionPolicy.canonicalWaitingOn(party, dataRoot: dataRoot) == "owner" {
                return try await impl_desk_set_status(invocation: invocation, turn: turn, input: DeskSetStatusArgs(waiting: handle, on: "owner", note: note),
                    state: state, confirmation: "Held for the user. Review their next message and use desk.wait with on:\"agent\" when answered.")
            }
        }
        let wait = try await Self.deskWait(on: input.on, store: store, turn: turn)
        let steer = PeerDataTaint.carried(turn: turn, surface: surface)
        let (filing, watches) = try await PartWakeCoordinator.withFileWatches(wait.trigger.signals, dataRoot: dataRoot, declaration: .queue) {
            try await MyQueue.setCausalWait(wait, on: handle, peers: steer.sources,
                fileAccess: turn.fileAccessCeiling, turn: turn.id, met: turn.metWaits, store: store, checking: nil)
        }
        let entry = filing.entry, change = filing.change
        let declared = entry.step.causalWait?.trigger ?? wait.trigger
        let why = entry.step.following.map { " · " + $0.reason() } ?? ""
        let confirmation = "desk.\(entry.item.alias) returns on \(declared.words)\(why), once unblocked."
        let receipt = DeskReceipt(handle: entry.item.handle, confirmation: confirmation, waitFor: declared.json)
        func confirmed(_ answer: JSONValue) -> JSONValue {
            .object(PartWakeCoordinator.fileWatchReceipt(watches, in: JSONValue.objectOrEmpty(answer)))
        }
        if let note {
            let op: DeskOp
            do { op = try await store.appendNote(entry.item.handle, text: note, author: "agent") }
            catch {
                let failure = ToolFailureError(
                    "The wait on desk.\(entry.item.alias) is saved: it comes back when \(declared.words) arrives. "
                        + "Saving its note did not confirm: \(error.localizedDescription)",
                    effects: change == .reused ? .unknown : .occurred, owner: "Desk",
                    nextCall: ToolFailureError.call("app", ["action": .string("desk.read"), "args": .object(["handle": .string(entry.item.handle)])]),
                    code: "desk_note_unconfirmed",
                    instruction: "The wait stands. Read this handle; add the note again only if the read does not show it.")
                return .object(JSONValue.objectOrEmpty(ChatToolOutcome.failure(error: failure, tool: "desk"))
                    .merging(["wait_for": declared.json, "handle": .string(entry.item.handle)]) { $1 })
            }
            return try confirmed(deskCommitted([op], receipt))
        }
        return try confirmed(receipt.answer(status: "ok", ["effects": .string(change == .reused ? "none" : "occurred")]))
    }


    func impl_desk_blocked_on(input: DeskBlockedOnArgs, state: DeskState) async throws -> JSONValue {
        let handle = try deskString(input.handle, "handle")
        let refs = deskCSV(input.blockedOn)
        let blockers = try refs.map { try resolveDeskRef($0, in: state, field: "blocked_on") }
        let store = deskStore()
        let saved: (item: DeskItem, ops: [DeskOp], blockers: [String])
        do {
            saved = try await store.setBlockedOn(handle, blockers: blockers)
        } catch let e as DeskError {
            return deskRefusal(e.errorDescription ?? "\(e)")
        }
        let aliases = saved.blockers.map { h in state.items.first { $0.handle == h }?.alias ?? h }
        let prefix = aliases.isEmpty
            ? "blockers cleared"
            : "blocked-on \(aliases.joined(separator: ","))"
        return try deskConfirm(saved.item, ops: saved.ops, prefix: prefix)
    }


    func impl_desk_defer(input: DeskDeferArgs) async throws -> JSONValue {
        let handle = try deskString(input.handle, "handle")
        let raw = input.until.trimmedNonEmpty
        let until: String? = (raw?.isEmpty == false) ? raw : nil
        let day = until.flatMap(DeskClock.parseDay)
        if let until, day == nil, DeskClock.parseISO(until) == nil {
            throw deskInvalid("until", reason: "until must be yyyy-MM-dd or an ISO timestamp.")
        }
        let store = deskStore()
        let settled: (prefix: String, item: DeskItem, ops: [DeskOp])
        do {
            settled = try await DurableFiles.withFileLock(store.opsPath) { () async throws -> (prefix: String, item: DeskItem, ops: [DeskOp]) in
                if let until,
                   let entry = try await MyQueue.entry(handle, store: store), entry.item.project == MyQueue.project, entry.step.action == nil,
                   case .at? = MyQueue.when(entry) {
                    var step = entry.step
                    step.sourceTime = nil
                    step.when = "at " + (day.map { DeskClock.nowISO($0) } ?? until)
                    let updated = try await MyQueue.update(entry, step: step, store: store)
                    var item = updated.entry.item
                    if item.deferUntil != nil { item = try await store.setDeferUntil(handle, until: nil).item }
                    return ("moved to \(until)", item, [])
                }
                let edit = try await store.setDeferUntil(handle, until: until)
                return (until.map { "deferred until \($0)" } ?? "defer cleared", edit.item, [edit.op])
            }
        } catch let error where error is DeskError || error is MyQueue.Superseded {
            return deskRefusal(error.localizedDescription)
        }
        return try deskConfirm(settled.item, ops: settled.ops, prefix: settled.prefix)
    }
}
