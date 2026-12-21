import PersistenceCore
import MacNerves
import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `NativeAgentEngine+InboxFace.swift` | Draw waiting requests, failures, grouped decisions and folded Inbox history. Derive permitted answer calls for Inbox, Today and Desk from each matter |

extension NativeAgentEngine {
    @MainActor func inboxFaceRead() -> PartFaces.Read {
        let owner = ForPerson.at(dataRoot)
        inbox.faceChanges?.cancel()
        inbox.faceChanges = Task { @MainActor [weak pages] in
            for await _ in await owner.changes(inboxOnly: true) {
                guard !Task.isCancelled, let pages else { return }
                await pages.refresh(page: "inbox")
            }
        }
        return { [weak self] in
            guard let self else { throw PartCallError(code: "inbox_closed", message: "The Inbox is not available.") }
            return try await inboxFace()
        }
    }

    @concurrent func inboxFace() async throws -> (PartFace, UInt64) {
        let now = Date()
        let epoch = UInt64(now.timeIntervalSince1970 * 1000)
        let matters = try await ForPerson.at(dataRoot).matters().filter(ForPerson.isRow)
        let active = matters.filter { [.unread, .read].contains(ForPerson.reading($0)) }
        let waiting = active.filter { $0.owes["decide"] != nil }
        let remaining = active.filter { $0.owes["decide"] == nil }
        let failed = matters.filter(ForPerson.unfinished) + remaining.filter { $0.face?.row?.tone == .failed }
        let news = remaining.filter { $0.face?.row?.tone != .failed }.sorted {
            let left = ForPerson.reading($0) == .unread, right = ForPerson.reading($1) == .unread
            return left != right ? left : ($0.at, $0.id) > ($1.at, $1.id)
        }
        let earlier = matters.filter {
            [.archived, .dismissed].contains(ForPerson.reading($0)) && !ForPerson.unfinished($0)
        }
        let history = await inboxHistoryRows(earlier)
        let since = now.addingTimeInterval(-24 * 60 * 60)
        let archived = earlier.filter { ForPerson.reading($0) == .archived }
        let recent = archived.filter { matter in
            guard let stamp = matter.outcome?.at ?? matter.updatedAt, let at = NativeTimestampFormat.parseISO8601(stamp) else { return false }
            return at >= since
        }
        let undated = archived.filter { matter in
            guard let stamp = matter.outcome?.at ?? matter.updatedAt else { return true }
            return NativeTimestampFormat.parseISO8601(stamp) == nil
        }.count
        let decided = news.filter { BodyDecidedRow.kind(of: $0) != nil }
        let told = news.filter { BodyDecidedRow.kind(of: $0) == nil }
        var sections: [PartFace.Section] = [
            .init(id: "waiting", title: "Waiting for you", style: .list,
                  footer: waiting.isEmpty ? "No requests in the current reading." : nil,
                  rows: waiting.map { inboxFaceRow($0, tone: .attention) }),
        ]
        if !failed.isEmpty {
            sections.append(.init(id: "went-wrong", title: "Went wrong", style: .list, rows: failed.map { inboxFaceRow($0, tone: .failed) }))
        }
        sections.append(.init(id: "news", title: "News", style: .list, footer: told.isEmpty ? "No news in the current reading." : nil,
                              rows: told.map { inboxFaceRow($0) }))
        if !decided.isEmpty {
            let unread = decided.filter { ForPerson.reading($0) == .unread }.count
            let decisions = decided.reduce(0) { $0 + BodyDecisionRollups.count($1) }
            sections.append(.init(id: "decided", title: "What I decided on my own", style: .list,
                footer: "\(decisions) \(decisions == 1 ? "decision" : "decisions")" + (unread == 0 ? "." : ", \(unread) unread."),
                rows: inboxDecisionGroups(decided.map { (matter: $0, row: inboxFaceRow($0)) }, section: "news", together: true),
                folded: true))
        }
        let counts = "\(recent.count) archived in the last day; \(earlier.count) put away in all."
            + (undated == 0 ? "" : " \(undated) have no date, so the last day's count leaves them out.")
        sections.append(.init(id: "earlier", title: "Earlier", style: .list, footer: counts,
                              rows: inboxDecisionGroups(zip(earlier, history).map { (matter: $0, row: $1) }, section: "earlier"),
                              folded: true))
        return (.init(title: "Inbox", line: "Requests, things that went wrong, and news.", sections: sections), epoch)
    }

    @concurrent func inboxAnswers() async throws -> [String: [PartFace.Action]] {
        let matters = try await ForPerson.at(dataRoot).matters()
        return matters.reduce(into: [:]) { answers, matter in
            if let actions = Self.inboxAnswers(for: matter) { answers[matter.id] = actions }
        }
    }

    static func inboxAnswers(for matter: Experience) -> [PartFace.Action]? {
        guard let row = matter.face?.row, matter.owes["decide"] != nil || row.tone == .failed else { return nil }
        let reading = ForPerson.reading(matter)
        guard reading == .unread || reading == .read else { return nil }
        let answers = inboxActions(matter, row: row, reading: reading).filter { $0.aside != true }
        return answers.isEmpty ? nil : answers
    }

    private func inboxDecisionGroups(_ entries: [(matter: Experience, row: PartFace.Row)], section: String,
                                     together: Bool = false) -> [PartFace.Row] {
        var kinds: [String: [(matter: Experience, row: PartFace.Row)]] = [:]
        for entry in entries {
            if let kind = BodyDecidedRow.kind(of: entry.matter) { kinds[kind, default: []].append(entry) }
        }
        var drawn: Set<String> = []
        return entries.compactMap { entry -> PartFace.Row? in
            guard let kind = BodyDecidedRow.kind(of: entry.matter), let group = kinds[kind], group.count > 1 else { return entry.row }
            guard drawn.insert(kind).inserted else { return nil }
            let unread = group.filter { ForPerson.reading($0.matter) == .unread }.count
            let newest = group.sorted { ($0.matter.at, $0.matter.id) > ($1.matter.at, $1.matter.id) }
            var actions: [PartFace.Action] = []
            if together {
                func ids(_ entries: [(matter: Experience, row: PartFace.Row)]) -> PartFace.Value { .array(entries.map { .string($0.matter.id) }) }
                let fresh = group.filter { ForPerson.reading($0.matter) == .unread }
                if !fresh.isEmpty {
                    actions.append(.init(id: "read", label: "Mark all read",
                        call: .init("inbox.mark_read", ["ids": ids(fresh), "reason": .string("read together from their Inbox row")])))
                }
                actions.append(.init(id: "archive", label: "Archive all", role: .destructive,
                    call: .init("inbox.archive", ["ids": ids(group), "reason": .string("put away together from their Inbox row")])))
            }
            return .init(id: section + ".decided." + kind, title: entry.row.title + ", and \(group.count - 1) more",
                         value: unread == 0 ? nil : "\(unread) unread", at: entry.row.at, symbol: entry.row.symbol, tone: entry.row.tone,
                         actions: actions.isEmpty ? nil : actions,
                         rows: together ? newest.map { var row = $0.row; row.actions = nil; return row } : newest.map { $0.row })
        }
    }

    private func inboxHistoryRows(_ matters: [Experience]) async -> [PartFace.Row] {
        let ids = Set(matters.flatMap { $0.evidence.filter { $0.source == Matter.approvals }.map(\.id) })
        guard !ids.isEmpty else { return matters.map { inboxHistoryRow($0) } }
        do {
            let records = try await ApprovalInbox(root: dataRoot).list(filter: .all)
            var faces: [String: Experience.Face] = [:]
            var receiptRetries: Set<String> = []
            for record in records where ids.contains(record.id) && record.status != "pending" {
                faces[record.id] = record.decisionExperience(dataRoot: dataRoot).face
                if ApprovalExecution.hasRetainedDeskClickReceipt(record, dataRoot: dataRoot) { receiptRetries.insert(record.id) }
            }
            return matters.map { matter in
                guard let ref = matter.evidence.first(where: { $0.source == Matter.approvals }) else { return inboxHistoryRow(matter) }
                guard let face = faces[ref.id] else {
                    return inboxHistoryRow(matter, unavailable: "The result of this approval was not saved.")
                }
                var row = inboxHistoryRow(matter, savedFace: face)
                if receiptRetries.contains(ref.id) {
                    let action = ApprovalExecution.saveDeskReceiptAction
                    row.actions = (row.actions ?? []) + [.init(id: action, label: "Save receipt", doors: ["mac"],
                        call: .init("inbox.act", ["id": .string(matter.id), "action": .string(action)]))]
                }
                return row
            }
        } catch {
            return matters.map { matter in
                inboxHistoryRow(matter, unavailable: matter.evidence.contains { $0.source == Matter.approvals }
                    ? "The saved approval result could not be read: \(NativeAppSecretRedactor.redactText(error.localizedDescription))" : nil)
            }
        }
    }

    private func inboxHistoryRow(_ matter: Experience, savedFace: Experience.Face? = nil, unavailable: String? = nil) -> PartFace.Row {
        guard let face = savedFace ?? matter.face, let row = face.row else {
            return .init(id: matter.id, title: "This item can't be shown.", detail: nil,
                         at: matter.at, tone: .attention)
        }
        var title = row.title
        var detail = Self.inboxBody(summary: row.detail, words: face.words)
        let card = face.from == InlineInteractionDelivery.source || matter.evidence.contains { $0.source == Matter.approvals }
        if card, matter.owes["decide"] != nil {
            let words = face.words.trimmingCharacters(in: .whitespacesAndNewlines)
            var receipt = words.components(separatedBy: "\n\n").filter { !$0.isEmpty }
            if let unavailable {
                title = "Unknown: the saved approval result is unavailable."
                detail = [unavailable, row.title]
            } else if !receipt.isEmpty {
                title = receipt.removeFirst()
                detail = [row.title] + receipt
                if let context = row.detail, context != face.words, !context.isEmpty { detail.append(context) }
            } else {
                title = "Unknown: no outcome words were recorded for this card."
                detail = [row.title]
            }
        }
        let retry = row.actions?.filter { $0.call?.action == "card.try_again" }
        return .init(id: matter.id, title: title, detail: detail.joined(separator: "\n\n"),
                     value: ForPerson.reading(matter).rawValue.capitalized, at: matter.at,
                     symbol: row.symbol ?? "bell.fill", tone: unavailable == nil ? row.tone : .attention,
                     actions: retry?.isEmpty == false ? retry : nil)
    }

    private static func inboxActions(_ matter: Experience, row: PartFace.Row, reading: ForPerson.Reading) -> [PartFace.Action] {
        let approval = matter.evidence.contains { $0.source == Matter.approvals }
        let declared = (row.actions ?? []).map { InboxActionRecord(id: $0.id, label: $0.label, description: nil) }
        return InboxActionVocabulary.actions(declared: declared, approvalLinked: approval).compactMap { answer in
            guard answer.id != "read" || reading == .unread else { return nil }
            let composed = row.actions?.first { $0.id == answer.id }
            guard let call = composed?.call ?? Self.inboxCall(answer.id, matter: matter.id, approval: approval) else { return nil }
            let declineID = approval ? InboxActionVocabulary.ApprovalAction.reject.rawValue : "reject"
            let role: PartFace.Action.Role? = ["archive", "dismiss", declineID].contains(answer.id) ? .destructive : composed?.role
            let aside = InboxActionVocabulary.inboxVerbs.contains { $0.id == answer.id } || composed?.aside == true
            return .init(id: answer.id, label: approval && answer.id == declineID ? "Decline" : answer.label, role: role, doors: composed?.doors,
                         call: call, aside: aside ? true : nil)
        }
    }

    private func inboxFaceRow(_ matter: Experience, tone: PartFace.Tone? = nil) -> PartFace.Row {
        guard let face = matter.face, let row = face.row else {
            return .init(id: matter.id, title: "This item can't be shown.", detail: nil,
                         at: matter.at, tone: .attention)
        }
        let reading = ForPerson.reading(matter)
        let actions = Self.inboxActions(matter, row: row, reading: reading)
        var detail = Self.inboxBody(summary: row.detail, words: face.words)
        let files = face.artifacts.filter { $0.source == Matter.files }.map(\.id)
        if !files.isEmpty { detail.append("Files: " + files.joined(separator: "\n")) }
        return .init(id: matter.id, title: row.title, detail: detail.joined(separator: "\n\n"),
                     value: [ForPerson.unfinished(matter) ? nil : reading == .unread ? "Unread" : reading.rawValue.capitalized, row.value]
                        .compactMap { $0 }.joined(separator: " · "),
                     at: row.at, symbol: row.symbol, tone: tone ?? row.tone, open: row.open,
                     actions: actions.isEmpty ? nil : actions)
    }

    private static func inboxBody(summary: String?, words: String) -> [String] {
        let parts = [summary, words].compactMap { $0 }.filter { !$0.isEmpty }
        guard parts.count == 2, let summary else { return parts }
        let clipped = summary == MobileDeskProjectionBounds.clipped(words, to: DeskNeedsUser.summaryLimit)
            || (summary.count == DeskNeedsUser.summaryLimit && words.hasPrefix(summary))
        return summary == words || clipped ? [words] : parts
    }

    private static func inboxCall(_ id: String, matter: String, approval: Bool) -> PartFace.Call? {
        let row: [String: PartFace.Value] = ["id": .string(matter)]
        let putAway: [String: PartFace.Value] = ["id": .string(matter), "reason": .string("put away from its Inbox row")]
        let request = matter.hasPrefix("interaction:")
        if approval, let decision = InboxActionVocabulary.ApprovalAction(rawValue: id) {
            switch decision {
            case .approve: return .init("inbox.approve", row)
            case .approveTask: return .init("inbox.act", row.merging(["action": .string(id)]) { $1 })
            case .reject: return .init("inbox.deny", row)
            }
        }
        switch id {
        case "reject" where request: return .init("inbox.not_now", row)
        case "act" where request: return .init("inbox.open_on_mac", row)
        case "act": return .init("inbox.act", row.merging(["action": .string("act")]) { $1 })
        case "open_approvals": return .init("inbox.open_approvals", row)
        case "read": return .init("inbox.mark_read", putAway)
        case "archive": return .init("inbox.archive", putAway)
        case "dismiss": return .init("inbox.dismiss", putAway)
        case _ where request && id.hasPrefix("interaction_choice_"): return .init("inbox.act", row.merging(["action": .string(id)]) { $1 })
        default: return nil
        }
    }
}
