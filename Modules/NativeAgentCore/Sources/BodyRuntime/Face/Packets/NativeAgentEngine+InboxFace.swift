import PersistenceCore
import MacNerves
import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `NativeAgentEngine+InboxFace.swift` | Draw what waits on the user whole, with whose words it carries, approved work still under way with its recorded decision and scope, failures, news and grouped decisions; Earlier reads its rows and their saved approvals when it is opened. Derive the permitted answer calls of a matter |

extension NativeAgentEngine {
    @MainActor func inboxFaceRead() -> PartFaces.SourcedRead {
        let owner = ForPerson.at(dataRoot)
        inbox.faceChanges?.cancel()
        inbox.faceChanges = Task { @MainActor [weak pages] in
            for await _ in await owner.changes(inboxOnly: true) {
                guard !Task.isCancelled, let pages else { return }
                await pages.changed(page: "inbox")
            }
        }
        return { [weak self] in
            guard let self else { throw PartCallError(code: "inbox_closed", message: "The Inbox is not available.") }
            return try await inboxFace()
        }
    }

    @concurrent func inboxFace() async throws -> (face: PartFace, epoch: UInt64, sources: [String: [String]]) {
        let now = Date()
        let epoch = UInt64(now.timeIntervalSince1970 * 1000)
        let waiting = await self.waiting.current().face
        let (matters, fresh, issue) = try await ForPerson.at(dataRoot).inboxNotes()
        let active = matters.filter { [.unread, .read].contains(ForPerson.reading($0)) }
        let asked = Dictionary(active.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let listed = waiting.records
        let remaining = active.filter { !listed.contains($0.id) && !DeskNeedsUser.isOpen($0) }
        let failed = matters.filter(ForPerson.unfinished) + remaining.filter { $0.face?.row?.tone == .failed }
        let news = remaining.filter { $0.face?.row?.tone != .failed }.sorted { ($0.at, $0.id) > ($1.at, $1.id) }
        let running = await inboxRunning()
        let putAway = matters.filter(Self.isPutAway)
        let underway = putAway.compactMap { matter in Self.approval(of: matter).flatMap { running[$0] }.map { inboxUnderwayRow(matter, $0) } }
        let earlier = putAway.filter { matter in Self.approval(of: matter).flatMap { running[$0] } == nil }
        let since = now.addingTimeInterval(-24 * 60 * 60)
        let recent = earlier.filter { matter in
            guard let stamp = matter.outcome?.at ?? matter.updatedAt, let at = NativeTimestampFormat.parseISO8601(stamp) else { return false }
            return at >= since
        }
        let decided = news.filter { BodyDecidedRow.kind(of: $0) != nil }
        let notes = news.filter { BodyDecidedRow.kind(of: $0) == nil }
        var sections: [PartFace.Section] = [
            .init(id: "waiting", title: "Waiting for you", style: .list,
                  footer: waiting.issue.map { "I couldn't read everything that waits on you.\n" + $0 }
                      ?? (waiting.matters.isEmpty ? "Nothing is waiting on you." : nil),
                  rows: waiting.matters.map { inboxWaitingRow($0, asked: $0.card.flatMap { asked[$0] }) }),
        ]
        if !underway.isEmpty {
            sections.append(.init(id: "under-way", title: "Under way", style: .list, rows: underway))
        }
        if !failed.isEmpty {
            sections.append(.init(id: "went-wrong", title: "Went wrong", style: .list, rows: failed.map { inboxFaceRow($0, tone: .failed) }))
        }
        sections.append(.init(id: "news", title: "Every note", style: .list, footer: issue ?? (notes.isEmpty ? "No notes." : nil),
                              rows: inboxNewRow(notes, fresh: fresh) + notes.map { inboxFaceRow($0, fresh: fresh.contains($0.id)) }))
        if !decided.isEmpty {
            sections.append(.init(id: "decided", title: "What I decided on my own", style: .list,
                footer: BodyDecidedRow.sum(decided.map(BodyDecisionRollups.count)).map { $0 == 1 ? "1 decision." : "\($0) decisions." },
                rows: inboxDecisionGroups(decided.map { (matter: $0, row: inboxFaceRow($0, fresh: fresh.contains($0.id))) }, section: "news", together: true),
                folded: true))
        }
        if !earlier.isEmpty {
            sections.append(.init(id: "put-away", style: .list, rows: [.init(id: Self.inboxEarlierItem, title: "Earlier",
                detail: "\(earlier.count) put away" + (recent.isEmpty ? "." : ", \(recent.count) in the last day."), expands: true)]))
        }
        return (.init(title: "Inbox", line: "Requests, things that went wrong, and news.", sections: sections), epoch, waiting.readingSources)
    }

    static let inboxEarlierItem = "earlier", inboxPutAwayItem = "earlier:"

    static func isPutAway(_ matter: Experience) -> Bool {
        [.archived, .dismissed].contains(ForPerson.reading(matter)) && !ForPerson.unfinished(matter)
    }

    @concurrent func inboxEarlierFace(_ item: String) async throws -> PartFace {
        guard item == Self.inboxEarlierItem else {
            let id = String(item.dropFirst(Self.inboxPutAwayItem.count))
            let rows = await inboxHistoryRows(try await ForPerson.at(dataRoot).matters().filter { matter in
                ForPerson.isRow(matter) && (matter.id == id || matter.evidence.contains { $0.source == Matter.approvals && $0.id == id })
            })
            guard !rows.isEmpty else {
                throw PartCallError(code: "item_unavailable", message: "This is no longer in the Inbox.")
            }
            return PartFace(sections: [.init(id: "put-away", style: .list, rows: rows)])
        }
        let running = await inboxRunning()
        let earlier = try await ForPerson.at(dataRoot).matters().filter { matter in
            ForPerson.isRow(matter) && Self.isPutAway(matter) && Self.approval(of: matter).flatMap { running[$0] } == nil
        }
        let history = await inboxHistoryRows(earlier)
        return PartFace(title: "Earlier", sections: [.init(id: "put-away", style: .list,
            rows: inboxDecisionGroups(zip(earlier, history).map { (matter: $0, row: $1) }, section: "earlier"))])
    }

    @concurrent public func inboxPutAwayRows(_ ids: Set<String>) async throws -> [PartFace.Row] {
        guard !ids.isEmpty else { return [] }
        return try await inboxPutAwayRows { ids.contains($0.id) }
    }

    @concurrent func inboxPutAwayRows(_ kept: @Sendable (Experience) -> Bool) async throws -> [PartFace.Row] {
        await inboxHistoryRows(try await ForPerson.at(dataRoot).matters().filter {
            ForPerson.isRow($0) && Self.isPutAway($0) && kept($0)
        })
    }

    private func inboxWaitingRow(_ matter: WaitingMatter, asked: Experience?) -> PartFace.Row {
        guard let asked else { return matter.row(whole: true) }
        let card = inboxFaceRow(asked, tone: .attention), own = Set(matter.actions.map(\.id))
        var row = matter.row(whole: true)
        let actions = matter.actions + (card.actions ?? []).filter { $0.aside == true && !own.contains($0.id) }
        row.actions = actions.isEmpty ? nil : actions
        if matter.kind != .desk { row.open = matter.kind == .inbox && Self.approval(of: asked) != nil ? nil : card.open }
        return row
    }

    private func inboxNewRow(_ news: [Experience], fresh: Set<String>) -> [PartFace.Row] {
        let unknown = news.filter(ForPerson.isUnknown)
        guard unknown.count > 1 else { return [] }
        let count = unknown.count { fresh.contains($0.id) }
        let title = [count > 0 ? "\(count) new" : nil, count < unknown.count ? "\(unknown.count) unread" : nil].compactMap { $0 }.joined(separator: " · ")
        return [.init(id: "news.new", title: title, actions: [.init(id: "read", label: "Mark all read",
            call: .init("inbox.mark_read", ["ids": .array(unknown.map { .string($0.id) }), "reason": .string("news read together from the Inbox")]))])]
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
            let newest = group.sorted { ($0.matter.at, $0.matter.id) > ($1.matter.at, $1.matter.id) }
            var actions: [PartFace.Action] = []
            if together {
                actions.append(.init(id: "archive", label: "Archive all", role: .destructive,
                    call: .init("inbox.archive", ["ids": .array(group.map { .string($0.matter.id) }), "reason": .string("put away together from their Inbox row")])))
            }
            let names = newest.compactMap { entry in
                BodyDecidedRow.words(of: entry.matter).map { (name: $0.name, count: BodyDecisionRollups.count(entry.matter)) }
            }
            let said = names.count == group.count ? BodyDecidedRow.words(of: newest[0].matter)?.together(names) : nil
            return .init(id: section + ".decided." + kind, title: said?.title ?? entry.row.title + ", and \(group.count - 1) more",
                         detail: said?.detail, at: entry.row.at, symbol: entry.row.symbol, tone: entry.row.tone,
                         actions: actions.isEmpty ? nil : actions,
                         rows: together ? newest.map { var row = $0.row; row.actions = nil; return row } : newest.map { $0.row })
        }
    }

    private static func approval(of matter: Experience) -> String? { matter.evidence.first { $0.source == Matter.approvals }?.id }

    private func inboxRunning() async -> [String: ApprovalRecord] {
        guard case .success(let records) = await waiting.current().approvals else { return [:] }
        return Dictionary(records.filter {
            $0.underway != nil && ApprovalExecutionOwners.shared.holds(root: dataRoot, approvalID: $0.id)
        }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private func inboxUnderwayRow(_ matter: Experience, _ record: ApprovalRecord) -> PartFace.Row {
        let words = record.underway
        return .init(id: matter.id, title: words?.decision ?? record.title, detail: words.map { $0.scope + "\n\n" + $0.progress },
                     at: record.resolvedAt ?? matter.at, symbol: matter.face?.row?.symbol ?? "bell.fill", tone: .live, running: true)
    }

    private func inboxHistoryRows(_ matters: [Experience]) async -> [PartFace.Row] {
        let linked = matters.contains { Self.approval(of: $0) != nil }
        let records: [String: ApprovalRecord]
        do {
            let saved = try await linked ? waiting.current().approvals.get() : []
            records = Dictionary(saved.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        } catch {
            return matters.map { matter in
                inboxHistoryRow(matter, unavailable: Self.approval(of: matter) == nil ? nil
                    : "The saved approval result could not be read: \(NativeAppSecretRedactor.redactText(error.localizedDescription))")
            }
        }
        let running = await linked ? inboxRunning() : [:], inbox = ApprovalInbox(root: dataRoot), day = Calendar.current.startOfDay(for: Date())
        return matters.map { matter in
            let id = Self.approval(of: matter), record = id.flatMap { records[$0] }
            if let record = id.flatMap({ running[$0] }) { return inboxUnderwayRow(matter, record) }
            if let row = InboxSettledRows.row(matter, record, root: dataRoot, on: day) { return row }
            guard id != nil else {
                let row = inboxHistoryRow(matter)
                InboxSettledRows.keep(row, matter, nil, root: dataRoot, on: day)
                return row
            }
            guard let record, record.status != "pending" else {
                return inboxHistoryRow(matter, unavailable: "The result of this approval was not saved.")
            }
            var row = inboxHistoryRow(matter, savedFace: inbox.withUnsavedResult(record).decisionExperience(dataRoot: dataRoot).face)
            if ApprovalExecution.hasRetainedDeskClickReceipt(record, dataRoot: dataRoot) {
                let action = ApprovalExecution.saveDeskReceiptAction
                row.actions = (row.actions ?? []) + [.init(id: action, label: "Save receipt", doors: ["mac"],
                    call: .init("inbox.act", ["id": .string(matter.id), "action": .string(action)]))]
            } else if record.executedAction != nil || record.approvalDecision != .approved {
                InboxSettledRows.keep(row, matter, record, root: dataRoot, on: day)
            }
            return row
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
                     value: ForPerson.isUnknown(matter) ? "New" : ForPerson.reading(matter).rawValue.capitalized, at: matter.at,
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

    private func inboxFaceRow(_ matter: Experience, tone: PartFace.Tone? = nil, fresh: Bool = true) -> PartFace.Row {
        guard let face = matter.face, let row = face.row else {
            return .init(id: matter.id, title: "This item can't be shown.", detail: nil,
                         at: matter.at, tone: .attention)
        }
        let reading = ForPerson.reading(matter)
        let actions = Self.inboxActions(matter, row: row, reading: reading)
        let decided = BodyDecidedRow.words(of: matter)
        let marks = [fresh && reading == .unread && !ForPerson.unfinished(matter) ? "New" : nil,
                     decided == nil ? nil : BodyDecidedRow.times(BodyDecisionRollups.count(matter))].compactMap { $0 }
        return .init(id: matter.id, title: decided?.title ?? row.title,
                     detail: decided == nil ? Self.inboxWords(matter).joined(separator: "\n\n") : nil,
                     value: marks.isEmpty ? nil : marks.joined(separator: " · "),
                     at: row.at, symbol: row.symbol, tone: tone ?? row.tone, open: row.open,
                     actions: actions.isEmpty ? nil : actions)
    }

    static func inboxWords(_ matter: Experience) -> [String] {
        guard let face = matter.face else { return [] }
        return inboxBody(summary: face.row?.detail, words: face.words)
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
