import NativeAgentShared
import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import SenseCore
import MacNerves
import MindCore
// Blueprint: | `ToolDispatcher+DeskMutations.swift` | `ToolDispatcher`; admit Desk edits and confirm saved work and closures |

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

    func deskRefusal(_ reason: String, extra: [String: JSONValue] = [:]) -> JSONValue {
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

    func deskConfirm(_ item: DeskItem, ops: [DeskOp], prefix: String, telling: String? = nil) throws -> JSONValue {
        let state = item.stateWords, handle = item.handle
        let label = "\(item.alias) \(item.kind.rawValue) " + (state == prefix ? "" : "(\(state)) ") + item.displayTitle(dataRoot: dataRoot, peerName: deskPeerName())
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
        let move = result.move
        let told = "\(item.alias) \(item.kind.rawValue) \(item.project) · \(item.title)"
        var receipt: [String: JSONValue] = ["effects": .string(result.changed ? "occurred" : "none")]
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
            let edit = try await store.appendWorkReceipt(handle, receipt: receipt)
            return try deskConfirm(edit.item, ops: [edit.op], prefix: "work logged")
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
        let continuation: (DeskContinuationTurn, String)?
        if input.remainingWork != nil {
            guard !status.isTerminal, let remaining = input.remainingWork.trimmedNonEmpty else {
                throw deskInvalid("remaining_work", reason: "remaining_work must be nonblank and attached to a nonterminal status. Nothing was changed.")
            }
            guard let journal = invocation.deskContinuation else {
                throw deskInvalid("remaining_work", reason: "remaining_work requires an accepted turn and an exact reply route. Nothing was changed.")
            }
            continuation = (journal, remaining)
        } else { continuation = nil }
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
        let sources = turn.steeringStamp(sources: PeerDataTaint.carried(turn: turn).sources)
        @Sendable func setStatus() async throws -> DeskStore.Edit {
            try await store.setStatus(handle, status: status, blockedReason: blockedReason, waitingOn: waitingOn,
                progress: progress, assignee: assignee, laneOf: laneOf, note: sight?.words, chosenRead: sight?.read, sources: sources)
        }
        let saved: DeskStore.Edit
        if let (journal, remaining) = continuation {
            saved = try await journal.attach(handle: handle, remainingWork: remaining, changing: setStatus)
        } else { saved = try await setStatus() }
        var ops = [saved.op]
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
            receipt = try deskConfirm(saved.item, ops: ops,
                prefix: (inlineWaitingOn != nil ? waitingOn : nil).map { "waiting on " + $0 } ?? "status set", telling: sight?.words)
        }
        guard status.isTerminal || waitingOn == "owner" || assignee == "owner" else { return receipt }
        return await judgingLinkedWork(receipt, ops: ops, started: started, turn: turn)
    }

    func impl_desk_update_item(input: DeskUpdateItemArgs) async throws -> JSONValue {
        let handle = try deskString(input.handle, "handle")
        let title = nonblankDoorText(input.title)
        let summary = nonblankDoorText(input.summary)
        if title == nil && summary == nil {
            throw deskInvalid("title", reason: "desk_update_item: provide at least one of title/summary")
        }
        let store = deskStore()
        let edit = try await store.updateTitle(handle, title: title, summary: summary)
        return try deskConfirm(edit.item, ops: [edit.op], prefix: "updated")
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
        let edit = try await store.addRef(handle, ref: ref)
        return try deskConfirm(edit.item, ops: [edit.op], prefix: DeskPiece.makeRef(ref) == nil ? "ref added (\(ref.kind.token))" : "piece laid")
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
        let edit = try await store.setCadence(handle, cadence: cadence)
        return try deskConfirm(edit.item, ops: [edit.op], prefix: "cadence \(mode.rawValue)")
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

    func deskCommitted(_ ops: [DeskOp], _ receipt: DeskReceipt, telling: String? = nil) throws -> JSONValue {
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
