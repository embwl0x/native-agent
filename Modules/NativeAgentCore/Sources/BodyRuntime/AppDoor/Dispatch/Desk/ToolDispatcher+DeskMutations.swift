import NativeAgentShared
import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import SenseCore
import MacNerves
import MindCore
// Blueprint: | `ToolDispatcher+DeskMutations.swift` | `ToolDispatcher`; raw mutation admission; checked waits and close |

func nonblankDoorText(_ text: String?) -> String? {
    text.trimmedNonEmpty == nil ? nil : text
}

extension ToolDispatcher {
    static func validateDeskMutationArguments(_ tool: String, input: [String: JSONValue]) throws {
        let key: String
        switch tool {
        case "desk_blocked_on": key = DeskBlockedOnArgs.blockedOnField.name
        case "desk_defer": key = DeskDeferArgs.untilField.name
        default: return
        }
        guard case .string? = input[key] else {
            throw ToolFailureError("\(key) is required as a string; use an explicit empty string to clear it. Nothing was changed.",
                argumentPath: "$." + key, effects: .none, code: "invalid_input")
        }
    }

    func deskInvalid(_ field: String, reason: String) -> ToolFailureError {
        ToolFailureError(reason, argumentPath: "$." + field, effects: .none, code: "invalid_input")
    }

    static func nameLedWait(_ field: String) -> ToolFailureError {
        ToolFailureError("""
            A wait that starts with the user's name does not say who owes the next move. Nothing was changed. \
            If the user owes it, wait on owner and put the question in the note. If someone else does, lead with their name or with what you are waiting for.
            """, argumentPath: "$." + field, effects: .none, code: "invalid_input")
    }

    static func nameLedWait(tool: String, input: [String: JSONValue], dataRoot: URL) -> ToolFailureError? {
        let named: (field: String, party: String)?
        switch tool {
        case "desk_wait": named = input["on"]?.stringValue.map { ("on", $0) }
        case "desk_set_status":
            let status = (input["status"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if status.lowercased().hasPrefix("waiting on ") { named = ("status", String(status.dropFirst("waiting on ".count))) }
            else { named = input["waiting_on"]?.stringValue.map { ("waiting_on", $0) } }
        default: named = nil
        }
        guard let named, OwnerAttentionPolicy.leadsWithOwnerName(named.party.trimmingCharacters(in: .whitespacesAndNewlines), dataRoot: dataRoot)
        else { return nil }
        return nameLedWait(named.field)
    }

    private func deskRefusal(_ reason: String, extra: [String: JSONValue] = [:]) -> JSONValue {
        var fields = extra
        fields["status"] = .string("refused")
        fields["reason"] = .string(reason)
        return .object(fields)
    }

    func deskString(_ value: String?, _ key: String) throws -> String {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw deskInvalid(key, reason: "\(key) must be a nonempty string.")
        }
        return value
    }

    func deskProject(_ value: String?, absent: String) throws -> String {
        guard let value else { return absent }
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw deskInvalid("project", reason: "project must be a nonempty string; leave it out to file under \(absent).")
        }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func deskStore() -> DeskStore {
        DeskStore(dataRoot: dataRoot)
    }

    func deskPeerName() -> (String) -> String? {
        do { return AgentScreen.peerName(identity: try AgentContactIdentity(dataRoot: dataRoot)) } catch { return { $0 } }
    }

    func deskConfirm(_ store: DeskStore, ops: [DeskOp], handle: String, prefix: String, telling: String? = nil) async throws -> JSONValue {
        let state: DeskState
        do { state = try await store.liveState() }
        catch {
            return deskCommittedFailure(ops, handle: handle, ToolFailureError(
                "\(prefix) committed for \(handle), but its current Desk state could not be read: \(error.localizedDescription)",
                effects: .occurred, owner: "Desk",
                code: "desk_confirmation_unavailable", instruction: "Read this handle before repeating the mutation."))
        }
        let item = state.items.first { $0.handle == handle }
        let label: String
        if let item {
            let state = item.stateWords
            label = "\(item.alias) \(item.kind.rawValue) " + (state == prefix ? "" : "(\(state)) ") + item.displayTitle(dataRoot: dataRoot, peerName: deskPeerName())
        } else {
            label = handle
        }
        guard !ops.isEmpty else {
            return try DeskReceipt(handle: handle, confirmation: "\(prefix): \(label)").answer(status: "ok")
        }
        return try deskCommitted(ops, DeskReceipt(handle: handle, confirmation: "\(prefix): \(label)"), telling: telling)
    }

    func deskCSV(_ value: String?) -> [String] {
        guard let raw = value else { return [] }
        return raw.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    static let deskItemTools: Set<String> = [
        "desk_set_status", "desk_wait", "desk_update_item", "desk_note", "desk_add_ref", "desk_set_cadence", "desk_set_notify",
        "desk_close", "desk_blocked_on", "desk_defer", "desk_work_log",
    ]

    func deskHeld(_ handle: String) async throws -> JSONValue? {
        guard let conflict = try await deskStore().runHold(handle) else { return nil }
        return conflict.refusal(handle)
    }

    func resolveDeskHandle(_ input: [String: JSONValue], in state: DeskState) throws -> String {
        guard case .string(let raw)? = input["handle"] else {
            throw ToolFailureError("Supply the item's handle from desk.read.", argumentPath: "$.handle", effects: .none, code: "invalid_input")
        }
        return try resolveDeskRef(raw, in: state)
    }

    func resolveDeskRef(_ raw: String, in state: DeskState, field: String = "handle") throws -> String {
        let r = DeskState.reference(raw)
        guard !r.isEmpty else {
            throw deskInvalid(field, reason: "\(field) must not be empty.")
        }
        let matches = try state.matching(raw, field: field)
        if matches.count == 1 { return matches[0].handle }
        throw deskInvalid(field, reason: "No live item has handle '\(r)'; desk.read lists the current handles.")
    }

    private func resolveDeskLaneRef(_ raw: String, in state: DeskState, updating handle: String? = nil) throws -> String {
        let reference = DeskState.reference(raw)
        guard !reference.isEmpty else {
            throw deskInvalid("lane_of", reason: "desk: empty lane_of reference")
        }
        let named = try? state.matching(raw, field: "lane_of")
        guard let laneParent = state.items.first(where: { $0.handle == reference || $0.alias == reference })
                ?? (named?.count == 1 ? named?.first : nil) else {
            throw deskInvalid("lane_of",
                reason: "desk: lane_of '\(reference)' is not a live Desk item"
            )
        }
        guard laneParent.handle != handle else {
            throw deskInvalid("lane_of", reason: "desk_set_status: an item cannot be its own lane_of parent")
        }
        return laneParent.handle
    }


    private func noteAuthor(_ turn: Turn) -> String {
        if case .tap? = turn.personAct?.by { return "owner" }
        return "agent"
    }

    func impl_desk_add_item(input: DeskAddItemArgs, turn: Turn, surface: String) async throws -> JSONValue {
        let kind = try deskKind(input.kind, "kind")
        let title = try deskString(input.title, "title").trimmingCharacters(in: .whitespacesAndNewlines)
        let parentRaw = input.parent.trimmedNonEmpty
        let summary = input.summary.trimmedNonEmpty
        let assignee = input.assignee.trimmedNonEmpty
        let laneRaw = input.laneOf.trimmedNonEmpty
        let until = input.until.trimmedNonEmpty
        let deferred = input.deferred.trimmedNonEmpty
        if let until, let deferred, until != deferred {
            throw deskInvalid("until", reason: "desk_add_item: until and defer must agree")
        }
        let park = until ?? deferred
        if let park, !DeskClock.isParseableDate(park) {
            throw deskInvalid("until", reason: "desk_add_item: until must be yyyy-MM-dd or an ISO timestamp; nothing was added")
        }
        let state = try await deskStore().liveState()
        let parent: String? = (parentRaw?.isEmpty == false) ? try resolveDeskRef(parentRaw!, in: state, field: "parent") : nil
        let laneOf: String? = (laneRaw?.isEmpty == false) ? try resolveDeskLaneRef(laneRaw!, in: state) : nil
        let project: String
        if let place = input.place {
            guard input.project == nil else { throw deskInvalid("place", reason: "Give either place or project.") }
            let name = try deskString(place, "place").trimmingCharacters(in: .whitespacesAndNewlines)
            let matches: [Projects.Place]
            do {
                let known = try await Projects.roots(dataRoot: dataRoot, turn: turn, surface: surface)
                matches = known.places.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
            } catch is CancellationError { throw CancellationError() }
            catch { throw ToolFailureError(error.localizedDescription, effects: .none, owner: "Projects") }
            guard matches.count == 1, let found = matches.first else {
                throw deskInvalid("place", reason: "I need one known project by name. Use project for a Desk bucket.")
            }
            project = found.name
        } else {
            project = try deskProject(input.project, absent: parent.flatMap { state.exactItem($0)?.project } ?? DeskItem.tasksProject)
        }
        let note = try input.note.map { try deskString($0, "note").trimmingCharacters(in: .whitespacesAndNewlines) }
        let store = deskStore()
        var step: DeskStep?
        if turn.personAct == nil {
            let steer = PeerDataTaint.carried(turn: turn)
            var filed = DeskStep(words: "", when: MyQueue.When.ownTurn.stored, peers: steer.sources, elevated: steer.elevated,
                                 session: turn.verifiedSessionID, origin: turn.originPrincipal,
                                 fileAccessCeiling: turn.fileAccessCeiling, turn: turn.id)
            filed.run = turn.run
            filed.ownWork = turn.ownWork
            if let refusal = OwnWork.filingRefusal(filed), (store.withAgentIdentity(assignee).assignee ?? "agent") == "agent" { return refusal }
            step = filed
        }
        let result: DeskStore.CreateResult
        do {
            result = try await store.createOrReuseEquivalentItem(
                kind: kind, project: project, title: title, parent: parent, summary: summary,
                assignee: assignee, laneOf: laneOf, deferUntil: park, step: step,
                reuseEquivalent: input.allowDuplicate != true, note: note.map { (text: $0, author: noteAuthor(turn)) }
            )
        } catch let conflict as DeskHoldConflict {
            return conflict.refusal()
        }
        let item = result.item
        let plan = result.reusedEquivalent || item.parent != nil || item.deferUntil != nil
            ? DeskSequencing.compute(items: state.items.filter { $0.handle != item.handle } + [item], now: Date()).byHandle[item.handle] : nil
        let move = DeskNextMove(item, in: state, plan: plan, dataRoot: dataRoot)
        let told = "\(item.alias) \(item.kind.rawValue) \(item.project) · \(item.title)"
        let changed = !result.reusedEquivalent || park != nil || result.noteOp != nil
        var receipt: [String: JSONValue] = ["effects": .string(changed ? "occurred" : "none")]
        if let op = result.noteOp { receipt["_desk_ops"] = deskOpsEvidence([op]) }
        let saved = note == nil ? "" : result.noteOp == nil ? " · note already there" : " · note saved"
        return try DeskAdded(handle: item.handle, alias: item.alias, disposition: result.reusedEquivalent ? "existing" : "created",
            created: !result.reusedEquivalent, nextMove: move.who, when: move.condition, deferUntil: item.deferUntil,
            confirmation: (result.reusedEquivalent ? "reused existing " : "created ") + told + saved,
            noteAt: note == nil ? nil : item.notes.last?.ts).answer(status: "ok", receipt)
    }


    func impl_desk_work_log(input: DeskWorkLogArgs) async throws -> JSONValue {
        let handle = try deskString(input.handle, "handle")
        let receipt = try deskString(input.receipt, "receipt").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !receipt.isEmpty else {
            throw deskInvalid("receipt", reason: "desk_work_log: receipt is empty")
        }
        let store = deskStore()
        do {
            let op = try await store.appendWorkReceipt(handle, receipt: receipt)
            return try await deskConfirm(store, ops: [op], handle: handle, prefix: "work logged")
        } catch let e as DeskError {
            return deskRefusal(e.errorDescription ?? "\(e)")
        }
    }


    func impl_desk_set_status(invocation: ChatToolInvocation, turn: Turn, input: DeskSetStatusArgs, state: DeskState,
                              confirmation: String? = nil) async throws -> JSONValue {
        let handle = try deskString(input.handle, "handle")
        let statusText = try deskString(input.status, "status").trimmingCharacters(in: .whitespacesAndNewlines)
        var statusRaw = statusText.lowercased()
        let inlineWaitingOn: String?
        let waitNote: String?
        if statusRaw.hasPrefix("waiting on ") {
            inlineWaitingOn = String(statusText.dropFirst("waiting on ".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            waitNote = input.reason.trimmedNonEmpty
            statusRaw = "blocked"
        } else { inlineWaitingOn = nil; waitNote = nil }
        let inlineReason: String?
        if statusRaw.hasPrefix("blocked:") {
            statusRaw = "blocked"
            inlineReason = String(statusText.dropFirst("blocked:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        } else { inlineReason = nil }
        let synonyms = ["cancelled": "canceled", "cancel": "canceled", "dropped": "canceled", "complete": "done", "completed": "done",
                        "finished": "done", "closed": "done", "in_progress": "now", "in progress": "now", "active": "now",
                        "doing": "now", "working": "now", "started": "now", "backlog": "todo"]
        statusRaw = synonyms[statusRaw] ?? statusRaw
        guard let status = DeskStatus(rawValue: statusRaw) else {
            throw ToolFailureError(
                "Unknown status '\(statusRaw)'; use \(DeskStatus.allCases.map(\.rawValue).joined(separator: "/")). To wait on anyone or anything, use desk.wait.",
                    argumentPath: "$.status", effects: .none, code: "invalid_input")
        }
        let reasons = [input.blockedReason.trimmedNonEmpty, input.reason.trimmedNonEmpty, inlineReason, waitNote]
            .compactMap { $0 }.filter { !$0.isEmpty }
        guard Set(reasons).count <= 1 else {
            throw deskInvalid("reason", reason: """
                desk_set_status: conflicting blocked reasons; blocked_reason, reason, wait note, and status text 'blocked: reason' must agree. \
                Nothing was changed.
                """)
        }
        let blockedReason = reasons.first
        let inlineParty = inlineWaitingOn.map { OwnerAttentionPolicy.canonicalWaitingOn($0, dataRoot: dataRoot) }
        let explicitParty = input.waitingOn.trimmedNonEmpty.map { OwnerAttentionPolicy.canonicalWaitingOn($0, dataRoot: dataRoot) }
        if let inlineParty, let explicitParty, inlineParty != explicitParty {
            throw deskInvalid("waiting_on", reason: "desk_set_status: waiting_on must agree with the contact named in status. Nothing was changed.")
        }
        let waitingOn = inlineParty ?? explicitParty
        if let waitingOn, OwnerAttentionPolicy.leadsWithOwnerName(waitingOn, dataRoot: dataRoot) {
            throw Self.nameLedWait(inlineParty != nil ? "status" : "waiting_on")
        }
        if status == .blocked, blockedReason == nil, waitingOn == nil {
            throw deskInvalid("reason", reason: """
                desk_set_status: blocked needs a blocked_reason. To wait on anyone or anything, use desk.wait. Nothing was changed.
                """)
        }
        let byTap = if case .tap? = turn.personAct?.by { true } else { false }
        let subject = state.items.first { $0.handle == handle }
        let handedOut = subject?.assignee.trimmedNonEmpty.map { $0 != "agent" } == true || input.assignee.trimmedNonEmpty.map { $0 != "agent" } == true
        if status == .blocked, waitingOn != "owner", !byTap, !handedOut, subject?.blockedOn.isEmpty != false {
            throw DeskWaitReading.refusal(waitingOn == nil ? "reason" : inlineParty != nil ? "status" : "waiting_on")
        }
        let progress = try input.progress.map { fields in
            guard let progress = DeskProgress(done: fields.done, total: fields.total, note: fields.note) else {
                throw deskInvalid("progress", reason: "desk_set_status: progress requires 0 <= done <= total and total > 0")
            }
            return progress
        }
        let assignee = input.assignee.trimmedNonEmpty
        let laneRaw = input.laneOf.trimmedNonEmpty
        let laneOf: String?
        if let laneRaw {
            laneOf = try resolveDeskLaneRef(laneRaw, in: state, updating: handle)
        } else {
            laneOf = nil
        }
        let store = deskStore()
        if input.remainingWork != nil {
            guard !status.isTerminal, let remaining = input.remainingWork.trimmedNonEmpty else {
                throw deskInvalid("remaining_work", reason: "remaining_work must be nonblank and attached to a nonterminal status. Nothing was changed.")
            }
            guard let journal = invocation.deskContinuation else {
                throw deskInvalid("remaining_work", reason: "remaining_work requires an accepted turn and an exact reply route. Nothing was changed.")
            }
            try await journal.attach(handle: handle, remainingWork: remaining)
        }
        if status.isTerminal {
            let open = DeskStore.descendants(of: handle, in: state).filter { !$0.status.isTerminal }
            if !open.isEmpty {
                let alias = state.items.first { $0.handle == handle }?.alias ?? handle
                let parts = open.prefix(6).map(\.alias).joined(separator: ", ") + (open.count > 6 ? ", …" : "")
                return deskRefusal("""
                    \(alias) still has \(open.count) open part\(open.count == 1 ? "" : "s") (\(parts)). desk.close with handle \"\(alias)\", \
                    subtree true\(status == .canceled ? ", canceled true" : "") and a reason closes them and it in one call.
                    """)
            }
        }
        let started = Date()
        let sight = status == .done ? await WorkRound.sight(handle, turn: turn)[handle] : nil
        let op = try await store.setStatus(
            handle,
            status: status,
            blockedReason: blockedReason,
            waitingOn: waitingOn,
            progress: progress,
            assignee: assignee,
            laneOf: laneOf,
            note: sight?.words, chosenRead: sight?.read,
            sources: turn.steeringStamp(sources: PeerDataTaint.carried(turn: turn).sources)
        )
        var ops = [op]
        if let waitNote {
            do { ops.append(try await store.appendNote(handle, text: waitNote)) }
            catch {
                let receipt = deskCommittedFailure(ops, handle: handle, ToolFailureError(
                    "The wait on \(handle) is recorded as its status, but saving its note did not confirm: \(error.localizedDescription)",
                    effects: .occurred, owner: "Desk",
                    nextCall: ToolFailureError.call("app", ["action": .string("desk.read"), "args": .object(["handle": .string(handle)])]),
                    code: "desk_note_unconfirmed",
                    instruction: "The wait stands. Read this handle; add the note again only if the read does not show it."))
                guard waitingOn == "owner" else { return receipt }
                return await judgingLinkedWork(receipt, ops: ops, started: started, turn: turn)
            }
        }
        let receipt: JSONValue
        if let confirmation { receipt = try deskCommitted(ops, DeskReceipt(handle: handle, confirmation: confirmation)) }
        else {
            receipt = try await deskConfirm(store, ops: ops, handle: handle,
                prefix: (inlineWaitingOn != nil ? waitingOn : nil).map { "waiting on " + $0 } ?? "status set", telling: sight?.words)
        }
        guard status.isTerminal || waitingOn == "owner" || assignee == "owner" else { return receipt }
        return await judgingLinkedWork(receipt, ops: ops, started: started, turn: turn)
    }

    func impl_desk_wait(invocation: ChatToolInvocation, turn: Turn, surface: String, input: DeskWaitArgs, state: DeskState) async throws -> JSONValue {
        let handle = try deskString(input.handle, "handle")
        let store = deskStore()
        let note = input.note.trimmedNonEmpty
        guard let current = state.items.first(where: { $0.handle == handle }), !current.status.isTerminal else {
            throw deskInvalid("handle", reason: "Name an open Desk item or queue step.")
        }
        if case .string(let raw)? = input.on, let party = raw.trimmedNonEmpty {
            if OwnerAttentionPolicy.leadsWithOwnerName(party, dataRoot: dataRoot) { throw Self.nameLedWait("on") }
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
        let since = DeskClock.nowISO(Date())
        if let source = input.source {
            let bound = try await QueueSourceTime.bind(source, field: "on", dataRoot: dataRoot)
            return try await impl_desk_wait(for: .at(bound.date), sourceTime: bound.source,
                since: since, on: handle, note: note, turn: turn, surface: surface, store: store)
        }
        if let cause = input.cause {
            return try await impl_desk_wait(for: DeskWaitReading.checked(cause, field: "on", dataRoot: dataRoot, turn: turn),
                since: since, on: handle, note: note, turn: turn, surface: surface, store: store)
        }
        let values = input.on?.values ?? []
        let ids = values.compactMap(\.trimmedNonEmpty)
        let correction = """
            desk.wait takes on: agent for my own time, owner (or the user's exact name, User, or human) for a user wait, a contact's name or a conversation id \
            for the next message there, \
            a Desk handle/number, an experience id (card, message, delivery or repair), a list of those dependency ids, \
            or one cause that brings the item back: \(DeskStep.CausalWait.Trigger.forms). note is optional.
            """
        guard !ids.isEmpty, ids.count == values.count else { throw ToolFailureError(correction, argumentPath: "$.on", effects: .none, code: "invalid_input") }
        var blockers: [String] = [], settled: [String] = []
        for id in ids {
            if let item = try state.matching(id, field: "on").first { blockers.append(item.handle); continue }
            var found = try await DeskWaitReading.experience(id.hasPrefix("approval:") ? String(id.dropFirst("approval:".count)) : id, dataRoot: dataRoot)
            if found == nil { found = try await DeskWaitReading.experience("interaction:" + id, dataRoot: dataRoot) }
            guard let experience = found else {
                if ids.count == 1, case .string? = input.on {
                    if let cause = try await DeskWaitReading.named(id, dataRoot: dataRoot, turn: turn) {
                        return try await impl_desk_wait(for: cause, since: since, on: handle, note: note, turn: turn, surface: surface, store: store)
                    }
                    if id.contains(where: \.isLetter), !id.lowercased().hasPrefix("desk."),
                       id.contains(where: \.isWhitespace) || id.allSatisfy({ $0.isLetter || "-'.".contains($0) }) {
                        throw DeskWaitReading.refusal("on")
                    }
                }
                throw ToolFailureError("Unknown condition \(id). " + correction, argumentPath: "$.on", effects: .none, code: "invalid_input")
            }
            if experience.isOpen { blockers.append("exp:" + experience.id) } else { settled.append(id) }
        }
        let ops = try await store.setBlockedOn(handle, blockers: blockers, waiting: true, note: note)
        return try deskCommitted(ops, DeskReceipt(handle: handle, confirmation: blockers.isEmpty ? "Conditions were already settled."
            : "Wait committed." + (settled.isEmpty ? "" : " Already settled: " + settled.joined(separator: ", "))))
    }


    private func impl_desk_wait(for cause: DeskStep.CausalWait.Trigger, sourceTime: DeskStep.SourceTime? = nil,
                                since: String, on handle: String, note: String?, turn: Turn, surface: String,
                                store: DeskStore) async throws -> JSONValue {
        let steer = PeerDataTaint.carried(turn: turn, surface: surface)
        let (entry, change) = try await MyQueue.setCausalWait(cause, sourceTime: sourceTime, since: since, on: handle, peers: steer.sources,
            fileAccess: turn.fileAccessCeiling, turn: turn.id, store: store, checking: nil)
        let declared = entry.step.causalWait?.trigger ?? cause
        let why = entry.step.following.map { " · " + $0.reason() } ?? ""
        let confirmation = "desk.\(entry.item.alias) returns on \(declared.words)\(why), once unblocked."
        let receipt = DeskReceipt(handle: entry.item.handle, confirmation: confirmation, waitFor: declared.json)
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
            return try deskCommitted([op], receipt)
        }
        return try receipt.answer(status: "ok", ["effects": .string(change == .reused ? "none" : "occurred")])
    }


    func impl_desk_update_item(input: DeskUpdateItemArgs) async throws -> JSONValue {
        let handle = try deskString(input.handle, "handle")
        let title = nonblankDoorText(input.title)
        let summary = nonblankDoorText(input.summary)
        if title == nil && summary == nil {
            throw deskInvalid("title", reason: "desk_update_item: provide at least one of title/summary")
        }
        let store = deskStore()
        let op = try await store.updateTitle(handle, title: title, summary: summary)
        return try await deskConfirm(store, ops: [op], handle: handle, prefix: "updated")
    }


    func impl_desk_note(input: DeskNoteArgs, turn: Turn) async throws -> JSONValue {
        let handle = try deskString(input.handle, "handle")
        let text = try deskString(input.text, "text").trimmingCharacters(in: .whitespacesAndNewlines)
        let store = deskStore()
        let op = try await store.appendNote(handle, text: text, author: noteAuthor(turn))
        return try deskCommitted([op], DeskReceipt(handle: op.handle, noteAt: op.ts, confirmation: "Note committed."))
    }


    func impl_desk_add_ref(input: DeskAddRefArgs) async throws -> JSONValue {
        let handle = try deskString(input.handle, "handle")
        let ref = DeskRef(kind: try DeskRefKind(request: input.refKind, fields: input.fields))
        try deskRequireMadeThing(ref)
        let store = deskStore()
        let op = try await store.addRef(handle, ref: ref)
        return try await deskConfirm(store, ops: [op], handle: handle, prefix: DeskPiece.makeRef(ref) == nil ? "ref added (\(ref.kind.token))" : "piece laid")
    }

    private func deskRequireMadeThing(_ ref: DeskRef) throws {
        guard case .url(let url, _) = ref.kind, url.lowercased().hasPrefix(DeskPiece.scheme) else { return }
        guard let made = DeskPiece.makeRef(address: url), MakeStudio.isRef(made) else {
            throw deskInvalid("url", reason: "desk_add_ref: a piece's url is make: and the Make ref of something I made, like make:3f2a1b9c "
                + "(make.read lists versions; page:make lists what I made). Nothing was laid.")
        }
        let meta: MakeStudio.Meta?
        do { meta = try MakeStudio(dataRoot: dataRoot).readMeta(made) } catch {
            throw ToolFailureError("desk_add_ref: Make could not read \(made): \(error.localizedDescription). Nothing was laid.",
                argumentPath: "$.url", effects: .none, code: "make_unreadable")
        }
        guard let meta, !meta.versions.isEmpty else {
            throw deskInvalid("url", reason: "desk_add_ref: nothing in Make is called \(made); page:make lists what I made. Nothing was laid.")
        }
    }


    func impl_desk_set_cadence(input: DeskSetCadenceArgs) async throws -> JSONValue {
        let handle = try deskString(input.handle, "handle")
        let modeRaw = try deskString(input.mode, "mode").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let mode = CadenceMode(rawValue: modeRaw) else {
            throw deskInvalid("mode",
                reason: "desk_set_cadence: unknown mode '\(modeRaw)' (expected one of \(CadenceMode.allCases.map(\.rawValue).joined(separator: "/")))"
            )
        }
        let cadence = Cadence(
            mode: mode,
            interval: nonblankDoorText(input.interval),
            staleAfter: nonblankDoorText(input.staleAfter),
            refreshSources: deskCSV(input.refreshSources)
        )
        let store = deskStore()
        let op = try await store.setCadence(handle, cadence: cadence)
        return try await deskConfirm(store, ops: [op], handle: handle, prefix: "cadence \(mode.rawValue)")
    }


    static func validateDeskClose(_ input: [String: JSONValue]) throws {
        for key in input.keys.sorted() where !key.hasPrefix("__") {
            guard let field = DeskCloseArgs.doorFields.first(where: { $0.name == key }) else {
                throw ToolFailureError("desk.close takes no \(key). Nothing was closed.", argumentPath: "$.\(key)", effects: .none, code: "invalid_input")
            }
            let flag = field.schema.objectValue?["type"] == .string("boolean")
            switch input[key] {
            case .string? where !flag, .bool? where flag: break
            default:
                throw ToolFailureError("desk.close \(key) must be a \(flag ? "boolean" : "string"). Nothing was closed.",
                    argumentPath: "$.\(key)", effects: .none, code: "invalid_input")
            }
        }
    }

    private func judgingLinkedWork(_ receipt: JSONValue, ops: [DeskOp], started: Date, turn: Turn) async -> JSONValue {
        guard let gap = await AgentJobStore(dataRoot: dataRoot).deskJudgment(ops, started: started, turn: turn),
              case .object(var fields) = receipt else { return receipt }
        fields["judgment_gap"] = .string(gap)
        return .object(fields)
    }

    func impl_desk_close(turn: Turn, input: DeskCloseArgs) async throws -> JSONValue {
        let started = Date()
        let handle = try deskString(input.handle, "handle")
        let outcome = input.reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !outcome.isEmpty else {
            throw ToolFailureError("reason must not be empty.", argumentPath: "$.reason", effects: .none, code: "invalid_input")
        }
        let canceled = input.canceled ?? false
        let subtree = input.subtree ?? false
        let sight = canceled ? [:] : await WorkRound.sight(handle, subtree: subtree, turn: turn)
        let store = deskStore()
        let expectedUpdatedAt = nonblankDoorText(input.expectedUpdatedAt)?.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        let sources = turn.steeringStamp(sources: PeerDataTaint.carried(turn: turn).sources)
        let refusedChanged = deskRefusal("desk.close: the item changed since expected_updated_at or is already closed; nothing was closed. "
            + "Read it again before closing it.", extra: ["effects": .string("none")])
        if subtree {
            do {
                switch try await store.closeSubtree(handle, expectedUpdatedAt: expectedUpdatedAt, outcome: outcome,
                                                   canceled: canceled, telling: sight, sources: sources) {
                case .changed: return refusedChanged
                case .already(let status):
                    return try DeskReceipt(handle: handle, already: status.rawValue, closed: 0, handles: [])
                        .answer(status: "ok", ["effects": .string("none")])
                case .closed(let aliases, let ops):
                    let told = ops.compactMap { op in sight[op.handle]?.words.map { op.handle == handle ? $0 : op.handle + ": " + $0 } }
                    let receipt = try deskCommitted(ops, DeskReceipt(handle: handle, confirmation: "Subtree close committed.",
                        closed: aliases.count, handles: aliases), telling: told.isEmpty ? nil : told.joined(separator: " "))
                    return await judgingLinkedWork(receipt, ops: ops, started: started, turn: turn)
                }
            } catch let conflict as DeskHoldConflict {
                return conflict.refusal()
            } catch let error as DeskError {
                return deskRefusal(error.localizedDescription, extra: ["closed": .int(0), "handles": .array([])])
            } catch is CancellationError {
                throw CancellationError()
            } catch let failure as ToolFailureError {
                throw failure
            } catch {
                throw ToolFailureError("Desk could not check the subtree: \(error.localizedDescription)", effects: .none)
            }
        }
        let summary = [outcome, sight[handle]?.words].compactMap { $0 }.joined(separator: " ")
        let op: DeskOp
        do {
            if let expectedUpdatedAt, !expectedUpdatedAt.isEmpty {
                guard let closed = try await store.closeItemIfUnchanged(handle, expectedUpdatedAt: expectedUpdatedAt, outcomeSummary: summary,
                                                                        canceled: canceled, chosenRead: sight[handle]?.read, sources: sources) else { return refusedChanged }
                op = closed
            } else {
                op = try await store.closeItem(handle, outcomeSummary: summary, canceled: canceled, chosenRead: sight[handle]?.read, sources: sources)
            }
        } catch let error as MyQueue.RunCleanupFailure {
            return try .object(AppToolExecutor.partSettlementFailure(
                JSONValue.objectOrEmpty(deskCommitted([], DeskReceipt(handle: handle, confirmation: canceled ? "Cancellation committed." : "Close committed."),
                                                      telling: sight[handle]?.words)),
                error: error.underlying, operation: "ability.queue_checkpoint_cleanup", id: error.runID, root: dataRoot))
        } catch let DeskError.closeRefusedTerminal(_, status) {
            return try DeskReceipt(handle: handle, already: status.rawValue,
                note: "\(handle) was already \(status.rawValue); its recorded outcome stands and nothing was changed. "
                    + "Reopen it first if that outcome is wrong.").answer(status: "ok", ["effects": .string("none")])
        } catch let e as DeskError {
            return deskRefusal(e.errorDescription ?? "\(e)")
        }
        let confirmation = if case .closeItem(_, .canceled) = op.body { "Cancellation committed." } else { "Close committed." }
        return try await judgingLinkedWork(deskCommitted([op], DeskReceipt(handle: op.handle, confirmation: confirmation), telling: sight[handle]?.words),
                                           ops: [op], started: started, turn: turn)
    }

    private func deskCommitted(_ ops: [DeskOp], _ receipt: DeskReceipt, telling: String? = nil) throws -> JSONValue {
        var told = receipt
        if let telling { told.confirmation = [receipt.confirmation, telling].compactMap { $0 }.joined(separator: " ") }
        return try told.answer(status: "ok", ["effects": .string("occurred"), "_desk_ops": deskOpsEvidence(ops)])
    }

    private func deskCommittedFailure(_ ops: [DeskOp], handle: String, _ failure: ToolFailureError) -> JSONValue {
        var fields = JSONValue.objectOrEmpty(ChatToolOutcome.failure(error: failure, tool: "desk"))
        fields["handle"] = .string(handle)
        fields["_desk_ops"] = deskOpsEvidence(ops)
        return .object(fields)
    }

    private func deskOpsEvidence(_ ops: [DeskOp]) -> JSONValue {
        .array(ops.map { op in
            if case .addRef(let ref) = op.body, case .step = ref.kind {
                return .object(["opId": .string(op.opId), "op": .string("add_ref"), "handle": .string(op.handle), "step_ref": .string(ref.refId)])
            }
            return .object((op.toJSON().objectValue ?? [:]).filter {
                ["opId", "op", "handle", "status", "waitingOn", "blockedOn", "ts", "text", "receipt"].contains($0.key)
            })
        })
    }



    func impl_desk_blocked_on(input: DeskBlockedOnArgs, state: DeskState) async throws -> JSONValue {
        let handle = try deskString(input.handle, "handle")
        let refs = deskCSV(input.blockedOn)
        let blockers = try refs.map { try resolveDeskRef($0, in: state, field: "blocked_on") }
        let store = deskStore()
        let ops: [DeskOp]
        do {
            ops = try await store.setBlockedOn(handle, blockers: blockers)
        } catch let e as DeskError {
            return deskRefusal(e.errorDescription ?? "\(e)")
        }
        let aliases = blockers.map { h in state.items.first { $0.handle == h }?.alias ?? h }
        let prefix = blockers.isEmpty
            ? "blockers cleared"
            : "blocked-on \(aliases.joined(separator: ","))"
        return try await deskConfirm(store, ops: ops, handle: handle, prefix: prefix)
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
        let settled: (prefix: String, ops: [DeskOp])
        do {
            settled = try await DurableFiles.withFileLock(store.opsPath) { () async throws -> (prefix: String, ops: [DeskOp]) in
                if let until,
                   let entry = try await MyQueue.entry(handle, store: store), entry.item.project == MyQueue.project, entry.step.action == nil,
                   case .at? = MyQueue.when(entry) {
                    var step = entry.step
                    step.sourceTime = nil
                    step.when = "at " + (day.map { DeskClock.nowISO($0) } ?? until)
                    let updated = try await MyQueue.update(entry, step: step, store: store)
                    if updated.item.deferUntil != nil { _ = try await store.setDeferUntil(handle, until: nil) }
                    return ("moved to \(until)", [])
                }
                let op = try await store.setDeferUntil(handle, until: until)
                return (until.map { "deferred until \($0)" } ?? "defer cleared", [op])
            }
        } catch let error where error is DeskError || error is MyQueue.Superseded {
            return deskRefusal(error.localizedDescription)
        }
        return try await deskConfirm(store, ops: settled.ops, handle: handle, prefix: settled.prefix)
    }


    private func deskKind(_ text: String?, _ key: String) throws -> DeskKind {
        guard let text else { return DeskItem.tasksKind }
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let kind = DeskKind(rawValue: raw) else {
            throw deskInvalid(key,
                reason: "desk_add_item: unknown kind '\(raw)' (expected one of \(DeskKind.allCases.map(\.rawValue).joined(separator: "/")))"
            )
        }
        return kind
    }

}
