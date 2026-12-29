import DeskCore
import MacNerves
import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `QuietInboxHost+Commands.swift` | Inbox command targeting, authority and receipts |


private struct QuietInboxTarget {
    let items: [InboxItemRecord]
    var ids: [String] = []
    var byID: [String: InboxItemRecord] = [:]
    var approval: (id: String, title: String)?
    var press: (item: InboxItemRecord, action: String)?
    var decided = false
    var person = false
    var provenance: ApprovalResolutionProvenance?
}

private struct QuietInboxRefusal: Error { let json: JSONValue }

extension QuietInboxHost {
    public func quietInboxFence(verb: String, input: [String: JSONValue], turn: Turn) async -> JSONValue? {
        if case .failure(let refusal) = await inboxGate(verb: verb, input: input, turn: turn) { return refusal.json }
        return nil
    }

    private func inboxGate(verb: String, input: [String: JSONValue], turn: Turn) async -> Result<QuietInboxTarget, QuietInboxRefusal> {
        func refuse(_ json: JSONValue) -> Result<QuietInboxTarget, QuietInboxRefusal> { .failure(QuietInboxRefusal(json: ChatToolOutcome.refusedBeforeRunning(
            json))) }
        func text(_ key: String) -> String { JSONValue.trimmedScalarTextOrEmpty(input[key]) }
        let items: [InboxItemRecord]
        do { items = try await self.readInbox() } catch {
            return refuse(AppToolExecutor.failure("inbox_unreadable",
                "The inbox didn't read (\(error.localizedDescription)). Try again; read \(AppToolExecutor.doorDoctor) if it keeps failing."))
        }
        var target = QuietInboxTarget(items: items)
        if verb == "list" { return .success(target) }
        target.person = AppToolExecutor.personDecided(tool: "inbox", input: input, turn: turn)

        var ids = [text("id")].filter { !$0.isEmpty }
        ids += JSONValue.trimmedScalarTextArray(input["ids"])
        guard !ids.isEmpty else {
            return refuse(AppToolExecutor.failure("missing_id", "Pass id (or ids). app {page:\"inbox\"} lists them."))
        }
        let byID = Dictionary(items.lazy.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for (index, given) in ids.enumerated() where byID[given] == nil {
            let matches = items.compactMap { $0.id.hasPrefix(given) ? $0.id : nil }
            if matches.count == 1 { ids[index] = matches[0]; continue }
            if matches.count > 1 {
                return refuse(.object(["status": .string("refused"), "reason": .string("ambiguous_id"), "id": .string(given),
                    "choices": .array(matches.prefix(8).map(JSONValue.string)),
                    "detail": .string("\(given) starts \(matches.count) notes' ids; pass the full id of the one you mean. Nothing was done.")]))
            }
            return refuse(.object(["status": .string("not_found"), "reason": .string("unknown_id"), "id": .string(given),
                "detail": .string("No note has id \(given). Read app {page:\"inbox\"} for the current ids.")]))
        }
        target.ids = ids
        target.byID = byID

        func decisionAuthority(_ item: InboxItemRecord) async -> JSONValue? {
            do {
                if !target.person, ids.count != 1 {
                    return AppToolExecutor.failure("owners_call",
                        "Answer one exact approval id on the user's own message; multiple approvals wait for the user's tap.")
                }
                target.provenance = try await ApprovalExecution.decisionProvenance(id: item.related_approval_id ?? item.id,
                    turn: target.person ? turn : turn.with(\.personAct, nil), dataRoot: self.dataRootOverride ?? inboxDataRoot)
                return nil
            } catch {
                return AppToolExecutor.ownedFailure(error, code: "approval_authority_unavailable", owner: "approval " + item.id,
                    instruction: "Read this card before another decision.", next: ["page": .string("inbox"), "item": .string(item.id)], effects: .none)
            }
        }

        switch verb {
        case "read":
            break
        case "archive", "dismiss", "mark_read":
            guard !text("reason").isEmpty else {
                return refuse(AppToolExecutor.failure("missing_reason",
                    "Say why in reason (a few words, e.g. \"stale test note\"). The action receipt records it."))
            }
            if verb != "mark_read" {
                for id in ids {
                    guard let item = byID[id], let approvalID = item.related_approval_id else { continue }
                    do {
                        let record = try await ApprovalInbox(root: self.dataRootOverride ?? inboxDataRoot).get(approvalID)
                        if record.status == "pending", let refusal = await decisionAuthority(item) { return refuse(refusal) }
                    } catch ApprovalInboxError.notFound {
                        continue
                    } catch {
                        return refuse(AppToolExecutor.failure("approval_unreadable",
                            "Approval \(approvalID) did not read; nothing was put away. \(error.localizedDescription)"))
                    }
                }
            }
        case "withdraw":
            guard ids.count == 1, let approvalID = byID[ids[0]]?.related_approval_id, !approvalID.isEmpty else {
                return refuse(AppToolExecutor.failure("no_approval",
                    "That note carries no approval. withdraw takes one note whose read shows approval_id."))
            }
            let root = self.dataRootOverride ?? ApprovalInbox.defaultDataRoot()
            do { target.approval = (approvalID, try await ApprovalInbox(root: root).ownWaitingAsk(approvalID).title) } catch {
                return refuse(AppToolExecutor.failure((error as? ToolFailureError)?.code ?? "approval_unreadable", error.localizedDescription))
            }
        default:
            guard ids.count == 1, let item = byID[ids[0]] else {
                return refuse(AppToolExecutor.failure("one_id", "\(verb) takes one id."))
            }
            let actions = inboxPresentation(item).actions
            let actionIDs = actions.map { InboxActionVocabulary.normalizedAction($0.id) }
            let shown = actions.compactMap { AppToolExecutor.noteButton(id: $0.id, label: $0.label) }
            let requested = verb == "repair" ? "repair" : verb == "not_now" ? "reject" : text("action").lowercased()
            if verb == "act", requested == ApprovalExecution.saveDeskReceiptAction {
                guard target.person, case .tap("mac", _, _, let page, let row)? = turn.personAct?.by,
                      page == "inbox" || page.hasPrefix("inbox/"), row == item.id, item.related_approval_id != nil else {
                    return refuse(AppToolExecutor.failure("owners_call", "Save the retained Desk receipt from its Inbox row on the Mac."))
                }
                target.press = (item, requested)
                return .success(target)
            }
            if verb == "act", item.source == self.interactionSource, ["reject", "deny"].contains(requested) {
                return refuse(AppToolExecutor.failure("use_not_now",
                    "A card's Not now is its own action: inbox.not_now. "
                    + "Nothing was done.", extra: ["actions": .array(shown.map { .string($0) })]))
            }
            let action = requested.isEmpty
                ? actionIDs.first(where: { ["act", "open_approvals", "repair"].contains($0) }) ?? ""
                : InboxActionVocabulary.normalizedAction(requested)
            if ["archive", "dismiss", "read", "view"].contains(action) {
                return refuse(AppToolExecutor.failure("use_verb",
                    "\(action) is its own here: " + (action == "read" || action == "view"
                        ? "app {page:\"inbox\", item:<id>} reads a note." : "use inbox.\(action).")))
            }
            guard !action.isEmpty, actionIDs.contains(action) else {
                return refuse(AppToolExecutor.failure("no_such_action",
                    action.isEmpty ? "This note has no action of its own; archive or dismiss it instead."
                        : "This note has no \(action) action. Its actions: \(shown.joined(separator: ", ")).",
                    extra: ["actions": .array(shown.map { .string($0) })]))
            }
            if item.source != self.interactionSource, InboxActionVocabulary.isApprovalDecision(action) {
                if let refusal = await decisionAuthority(item) { return refuse(refusal) }
            }
            let fullMac = await AppToolExecutor.freshQuietPosture(
                dataRoot: self.dataRootOverride ?? PersistenceCore.defaultDataRoot())?.name == AppToolExecutor.fullMacModeName
            let opensForUser = item.source == self.interactionSource && action == "act"
            if !target.person, !fullMac, opensForUser {
                return refuse(AppToolExecutor.failure("opens_for_owner",
                    """
                        That card's Open on Mac only opens it for the user at the Mac (inbox.open_on_mac is theirs). inbox.not_now declines it; if it is \
                        stale, inbox.archive or inbox.dismiss it with a reason.
                        """,
                    extra: ["id": .string(item.id)]))
            }
            let fence = opensForUser || target.person ? nil : await inboxFloor(item, action: action, dataRoot: self.inboxDataRoot)
            if !fullMac, let fence {
                return refuse(AppToolExecutor.failure("owners_call",
                    "That's the user's — leave it for them (\(fence)). If it is stale, archive or dismiss it with a reason.",
                    extra: ["id": .string(item.id), "action": .string(action)]))
            }
            target.press = (item, action)
            target.decided = !target.person && (opensForUser || fence != nil)
        }
        return .success(target)
    }

    public func quietInbox(verb: String, input: [String: JSONValue], turn: Turn) async throws -> JSONValue {
        let target: QuietInboxTarget
        switch await inboxGate(verb: verb, input: input, turn: turn) {
        case .failure(let refusal): return refusal.json
        case .success(let ready): target = ready
        }
        if verb == "list" {
            return try await inboxList(target.items, filter: JSONValue.trimmedScalarTextOrEmpty(input["filter"]), limit: input["limit"], turn: turn)
        }
        let (ids, byID) = (target.ids, target.byID)
        let selected = ids.compactMap { id in byID[id].map { (id: id, item: $0) } }

        switch verb {
        case "read": return try await readNotes(selected, turn: turn)
        case "archive", "dismiss", "mark_read":
            return try await settleNotes(selected, verb: verb, person: target.person, turn: turn)
        case "withdraw":
            let (approvalID, title) = target.approval!
            do {
                try await ApprovalInbox(root: self.dataRootOverride ?? ApprovalInbox.defaultDataRoot()).withdraw(approvalID)
            } catch {
                return AppToolExecutor.ownedFailure(error, code: "withdraw_failed", owner: "approval \(approvalID)",
                    instruction: "Read this approval note before another change; withdrawal was not verified.",
                    next: ["page": .string("inbox"), "item": .string(ids[0])], effects: .unknown)
            }
            await self.refreshInboxSurfaces()
            return try InboxActed(id: ids[0], detail: "Withdrew \(title). Nothing it asked for will run.", approvalId: approvalID).answer(status: "ok")
        default: return try await pressNote(target, input: input, turn: turn)
        }
    }

    private func readNotes(_ selected: [(id: String, item: InboxItemRecord)], turn: Turn) async throws -> JSONValue {
        var notes: [JSONValue] = []
        let waiting = await inboxWaiting(), needsYou = waiting.records
        waiting.mark(selected.map(\.id), turn: turn, dataRoot: dataRootOverride ?? inboxDataRoot)
        for (_, item) in selected {
            var row = inboxRow(item, needsYou: needsYou.contains(item.id), full: true)
            if item.source == "rem_cycle" {
                do {
                    guard let id = item.related_approval_id else {
                        throw ToolFailureError("The linked REM approval is unavailable.", effects: .none)
                    }
                    let record = try await ApprovalInbox(root: dataRootOverride ?? inboxDataRoot).get(id)
                    guard record.action == "rem.proposal" else {
                        throw ToolFailureError("The linked approval is not a REM proposal.", effects: .none)
                    }
                    row.proposalReview = record.payloadPreview
                } catch {
                    row.proposalReviewUnavailable = error.localizedDescription
                }
            }
            notes.append(.object(try row.fields()))
        }
        return .object(["status": .string("ok"), "notes": .array(notes)])
    }

    private func settleNotes(_ selected: [(id: String, item: InboxItemRecord)], verb: String, person: Bool, turn: Turn) async throws -> JSONValue {
        let action = verb == "mark_read" ? "read" : verb
        var done: [InboxSettled.Row] = []
        var skipped: [InboxSettled.Settled] = []
        var seen = Set<String>()
        for (id, item) in selected where seen.insert(id).inserted {
            if action == "read", !item.isActivityPending {
                skipped.append(.init(id: id, status: item.status))
                continue
            }
            do {
                try await self.performInboxAction(id, action: action, quiet: !person,
                    dataRootOverride: self.dataRootOverride, turn: turn)
                done.append(.init(id: id, was: item.status))
            } catch {
                await self.refreshInboxSurfaces()
                return AppToolExecutor.failure("write_failed",
                    "\(error.localizedDescription) Nothing after \(id) was touched; retry with the ids not in done.",
                    extra: ["done": .array(done.map { .string($0.id) }), "id": .string(id), "effects": .string(done.isEmpty ? "unknown" : "partial")])
            }
        }
        await self.refreshInboxSurfaces()
        let expected = action == "read" ? "read" : action == "archive" ? "archived" : "dismissed"
        let after: [InboxItemRecord]
        do { after = try await self.readInbox() }
        catch {
            return try InboxSettled(
                detail: "The actions in done completed. Their current state could not be read; do not repeat them on that evidence.",
                done: done, skippedAlreadySettled: skipped, verification: "unknown", readbackError: error.localizedDescription)
                .answer(status: "ok", ["effects": .string(done.isEmpty ? "none" : "occurred")])
        }
        var unstuck: [String] = []
        var unobserved: [String] = []
        let statuses = Dictionary(after.lazy.map { ($0.id, $0.status) }, uniquingKeysWith: { first, _ in first })
        done = done.map { row in
            var row = row
            guard let now = statuses[row.id] else {
                row.verification = "unknown"
                unobserved.append(row.id)
                return row
            }
            row.now = now
            if now != expected { unstuck.append(row.id) }
            return row
        }
        var settled = InboxSettled(done: done, skippedAlreadySettled: skipped, verification: unobserved.isEmpty ? "observed" : "unknown")
        if !unobserved.isEmpty {
            settled.unobservedIds = unobserved
            settled.detail = """
                Completed actions remain in done; cards absent from this live read have unknown verification and may have moved to the archive.
                """
        }
        guard unstuck.isEmpty else {
            settled.detail = """
                Written, but \(unstuck.joined(separator: ", ")) now read as not \(expected). See now on each; the readback does not establish why the \
                state changed.
                """
            return try settled.answer(status: "did_not_stick", ["ok": .bool(false), "effects": .string("occurred")])
        }
        return try settled.answer(status: "ok")
    }

    private func pressNote(_ target: QuietInboxTarget, input: [String: JSONValue], turn: Turn) async throws -> JSONValue {
        let (item, action) = target.press!
        let acted: InboxActed
        do {
            if action == ApprovalExecution.saveDeskReceiptAction, let approvalID = item.related_approval_id {
                try await ApprovalExecution.saveRetainedDeskClickReceipt(approvalID, dataRoot: dataRootOverride ?? inboxDataRoot)
                acted = InboxActed(id: item.id, detail: "Desk approval receipt saved.", action: action, approvalId: approvalID)
            } else if let provenance = target.provenance, let approvalID = item.related_approval_id {
                let record = try await self.resolveApproval(id: approvalID, decision: action, provenance: provenance)
                await self.refreshInboxSurfaces()
                let said = record.detail ?? "no words came back"
                let ran: String
                switch record.executionAccount {
                case .notRun?: ran = " It did not run: \(said)."
                case .ran? where record.executionResultClass.isFailure: ran = " What it ran did not succeed: \(said)."
                case .ran?, nil: ran = ""
                case let account?:
                    ran = " " + account.words(record.executionResultClass.receipt.label) + " Read what it touches before doing it again: \(said)."
                }
                let decided = (record.decision ?? action).capitalized
                let words = (record.title.count <= 60 ? "\(decided): \(record.title)." : "\(decided).") + ran
                acted = InboxActed(id: item.id, detail: words, action: action, approvalId: approvalID,
                                   verification: record.outcomeUnconfirmed ? "unknown" : nil)
            } else {
                try await self.performInboxAction(item.id, action: action, quiet: !target.person,
                    dataRootOverride: self.dataRootOverride, turn: turn)
                await self.refreshInboxSurfaces()
                if target.decided {
                    BodyDecidedRow.post(turn: turn, requester: "Full Mac", tool: "inbox.\(action)",
                                           sessionID: input["__session_id"]?.scalarText,
                                           dataRoot: self.dataRootOverride ?? PersistenceCore.defaultDataRoot())
                }
                acted = InboxActed(id: item.id, detail: self.inboxActDescription(item, action: action), action: action)
            }
        } catch {
            return AppToolExecutor.ownedFailure(error, code: "inbox_act_failed", owner: "inbox \(item.id) action \(action)",
                instruction: "Read this note's current state and resolve the reported cause before acting again.",
                next: ["page": .string("inbox"), "item": .string(item.id)], effects: .unknown)
        }
        return try acted.answer(status: "ok")
    }

    private func inboxWaiting() async -> WaitingFace {
        await WaitingList.at(dataRootOverride ?? PersistenceCore.defaultDataRoot()).refresh().face
    }

    private func inboxList(_ items: [InboxItemRecord], filter: String, limit: JSONValue?, turn: Turn) async throws -> JSONValue {
        let waiting = await inboxWaiting(), leads = Set(waiting.matters.compactMap(\.card)), folded = waiting.records.subtracting(leads)
        let note = { (item: InboxItemRecord) in
            (id: item.id, says: JSONValue.object(try self.inboxRow(item, needsYou: leads.contains(item.id), full: false).fields()))
        }
        let filter = filter.isEmpty ? "active" : filter.lowercased()
        let maximum = turn.reach.rows(limit?.integerValue.flatMap(Int.init(exactly:)), usual: 30, most: 200)
        let count: Int
        let shown: [(id: String, says: JSONValue)]
        if filter == "needs_you" {
            let byID = Dictionary(items.lazy.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            count = waiting.matters.count
            shown = try waiting.matters.prefix(maximum).map { matter in
                try matter.card.flatMap { byID[$0] }.map(note) ?? (id: matter.rowID, says: matter.facts)
            }
        } else {
            let kept: [InboxItemRecord]
            switch filter {
            case "active": kept = items.filter { !folded.contains($0.id) && !inboxPresentation($0).hidden }
            case "unread": kept = items.filter { $0.normalizedStatus == "unread" && !folded.contains($0.id) }
            case "all": kept = items
            default: return AppToolExecutor.failure("unknown_filter", "filter is active, unread, needs_you or all.")
            }
            count = kept.count
            shown = try kept.prefix(maximum).map(note)
        }
        waiting.mark(shown.map(\.id), turn: turn, dataRoot: dataRootOverride ?? inboxDataRoot)
        var listed: [String: JSONValue] = [
            "status": .string("ok"), "count": .int(Int64(count)), "shown": .int(Int64(shown.count)),
            "needs_you_count": waiting.count.map { JSONValue.int(Int64($0)) } ?? .null,
            "notes": .array(shown.map(\.says)),
        ]
        if !waiting.isWhole { listed["needs_you_unread"] = .string(waiting.issue ?? "What waits on the user could not be read.") }
        return .object(listed)
    }

    private func inboxRow(_ item: InboxItemRecord, needsYou: Bool, full: Bool) -> InboxNote {
        var row = InboxNote(id: item.id, title: item.title, source: item.source, severity: item.severity, status: item.status,
            createdAt: item.created_at, lane: item.isSystemLane ? "system" : "for_you", needsYou: needsYou,
            actions: inboxPresentation(item).actions.map { "\($0.id): \($0.label)" })
        guard full else {
            row.summary = String(item.summary.prefix(160))
            return row
        }
        let detail = String((item.detail ?? "").prefix(4_000))
        if detail.isEmpty || !detail.hasPrefix(item.summary) { row.summary = item.summary }
        if !detail.isEmpty { row.detail = detail }
        row.readAt = item.read_at
        if let approval = item.related_approval_id, !approval.isEmpty { row.approvalId = approval }
        if let files = item.related_paths, !files.isEmpty { row.files = files }
        return row
    }

    private func inboxFloor(_ item: InboxItemRecord, action: String, dataRoot: URL) async -> String? {
        guard item.source == self.interactionSource else { return nil }
        if action == "reject" { return nil }
        let found: InlineInteraction?
        do { found = try await self.interactionForInboxItem(item.id, dataRoot: dataRoot) }
        catch { return "its card is unavailable: " + TurnSecretRedactor.redactText(error.localizedDescription) }
        guard let card = found else {
            return "its card no longer reads, so what it would grant is unknown"
        }
        switch card.kind {
        case .permission: return "it grants a macOS permission"
        case .connector, .apiKey: return "it signs in"
        case .capability: return "it raises Trust"
        case .unknown: return "its card is a kind this build doesn't know"
        case .choose, .modelChoice:
            return action.hasPrefix("interaction_choice_") ? "it is the user's answer to give" : nil
        }
    }

}
