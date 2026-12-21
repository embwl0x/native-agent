import Foundation
import PersistenceCore
import NativeAgentShared
// Blueprint: | `DeskStore+Reduction.swift` | `DeskStore`: `compact`, `aliasSeq`, `orderByAlias` |

extension DeskStore {

    static func compact(base: DeskCompactionBase?, _ ops: [DeskOp]) -> DeskState {
        Reduction(base: base, ops).state
    }

    struct Reduction {
        private var byHandle: [String: DeskItem] = [:]
        private var createOrder: [String] = []
        private var archived: Set<String> = []
        private var accounting: DeskState
        private var lastStamp: String?

        init(base: DeskCompactionBase?, _ ops: [DeskOp]) {
            accounting = base?.state ?? DeskState(items: [], generatedTs: "")
            for item in accounting.items {
                byHandle[item.handle] = item
                createOrder.append(item.handle)
            }
            apply(ops[...])
        }

        mutating func apply(_ ops: ArraySlice<DeskOp>) {
            guard let last = ops.last else { return }
            DeskStore.applyCompactionTail(ops, byHandle: &byHandle, createOrder: &createOrder, archived: &archived, accounting: &accounting)
            lastStamp = last.ts
        }

        private var revision: String { max(accounting.generatedTs, lastStamp ?? "") }

        var retentionDay: String? { DeskClock.parseISO(revision).map(DeskClock.dayStamp) }

        var state: DeskState { state(retainingWorkOn: retentionDay) }

        func state(retainingWorkOn day: String?) -> DeskState {
            DeskStore.retainCompactedState(revision: revision, currentDay: day, byHandle: byHandle, createOrder: createOrder,
                archived: archived, accounting: accounting)
        }
    }

    private static func applyCompactionTail(_ ops: ArraySlice<DeskOp>, byHandle: inout [String: DeskItem], createOrder: inout [String],
        archived: inout Set<String>, accounting: inout DeskState) {
        for op in ops {
            switch op.body {
            case let .createItem(alias, kind, project, title, parent, summary, assignee, laneOf, origin, pursuit, findingKey):
                if byHandle[op.handle] == nil { createOrder.append(op.handle) }
                byHandle[op.handle] = DeskItem(
                    handle: op.handle, alias: alias, parent: parent, kind: kind,
                    status: .watch, project: project, title: title, summary: summary,
                    assignee: assignee, laneOf: laneOf,
                    cadence: Cadence(), notify: NotifyPolicy(),
                    openedAt: op.ts, updatedAt: op.ts,
                    origin: origin, pursuit: pursuit, workAttempts: op.workAttempts, findingKey: findingKey
                )
                if let laneOf { byHandle[laneOf]?.pursuit?.ending = nil }
                for attempt in op.workAttempts where attempt.disposition != .unstarted {
                    accounting.chargeWorkSlot(handle: op.handle, day: attempt.day, id: attempt.attemptId)
                }
            case let .openPursuit(alias, project, title, summary, pursuit, notify):
                if byHandle[op.handle] == nil { createOrder.append(op.handle) }
                byHandle[op.handle] = DeskItem(
                    handle: op.handle, alias: alias, parent: nil, kind: .project,
                    status: .watch, project: project, title: title, summary: summary,
                    cadence: Cadence(), notify: notify,
                    openedAt: op.ts, updatedAt: op.ts,
                    origin: .agent, pursuit: pursuit, workAttempts: op.workAttempts
                )
                for attempt in op.workAttempts where attempt.disposition != .unstarted {
                    accounting.chargeWorkSlot(handle: op.handle, day: attempt.day, id: attempt.attemptId)
                }
            case let .setStatus(status, blockedReason, waitingOn, progress, assignee, laneOf):
                guard var item = byHandle[op.handle] else { continue }
                let ended = !item.status.isTerminal && status.isTerminal
                if status.isTerminal || waitingOn != nil || status == .blocked { item.pursuit?.ending = nil }
                item.status = status
                item.blockedReason = blockedReason
                item.waitingOn = waitingOn
                if let progress { item.progress = progress }
                if let assignee { item.assignee = assignee }
                if let laneOf { item.laneOf = laneOf }
                if status.isTerminal {
                    if item.closedAt == nil { item.closedAt = op.ts }
                } else {
                    item.closedAt = nil
                    if let lane = item.laneOf { byHandle[lane]?.pursuit?.ending = nil }
                }
                item.updatedAt = op.ts
                byHandle[op.handle] = item
                if ended { recordEnding(item, op: op, outcome: progress?.note, in: &byHandle) }
            case let .updateTitle(title, summary, refs):
                guard var item = byHandle[op.handle] else { continue }
                if let title, !title.isEmpty { item.title = title }
                if let summary, !summary.isEmpty { item.summary = summary }
                if let refs { item.refs = refs }
                item.updatedAt = op.ts
                byHandle[op.handle] = item
            case let .addRef(ref):
                guard var item = byHandle[op.handle] else { continue }
                Self.appendRefCapped(&item, ref)
                if case .step(let step) = ref.kind, step.causalWait != nil { item.pursuit?.ending = nil }
                item.updatedAt = op.ts
                byHandle[op.handle] = item
            case let .appendNote(text, author, releaseCondition, carriedOccurrence, review):
                guard var item = byHandle[op.handle] else { continue }
                let note = DeskNote(ts: op.ts, text: text, author: author, releaseCondition: releaseCondition,
                                    carriedOccurrence: carriedOccurrence, review: review)
                Self.appendNoteCapped(&item, note)
                item.updatedAt = op.ts
                byHandle[op.handle] = item
            case let .vetoPursuit(note):
                guard var item = byHandle[op.handle] else { continue }
                item.pursuit?.ending = nil
                item.status = .canceled
                item.blockedReason = nil
                item.waitingOn = nil
                if item.closedAt == nil { item.closedAt = op.ts }
                if !item.notes.contains(where: { $0.text == note }) {
                    Self.appendNoteCapped(&item, DeskNote(ts: op.ts, text: note))
                }
                item.updatedAt = op.ts
                byHandle[op.handle] = item
            case let .setCadence(cadence):
                guard var item = byHandle[op.handle] else { continue }
                item.cadence = cadence
                item.updatedAt = op.ts
                byHandle[op.handle] = item
            case let .setNotify(policy):
                guard var item = byHandle[op.handle] else { continue }
                let lastNotifiedAt = item.notify.lastNotifiedAt
                item.notify = policy
                item.notify.lastNotifiedAt = lastNotifiedAt
                item.updatedAt = op.ts
                byHandle[op.handle] = item
            case let .closeItem(outcomeSummary, status):
                guard var item = byHandle[op.handle] else { continue }
                item.pursuit?.ending = nil
                item.status = status
                item.summary = outcomeSummary
                item.closedAt = op.ts
                item.updatedAt = op.ts
                byHandle[op.handle] = item
                recordEnding(item, op: op, outcome: outcomeSummary, in: &byHandle)
            case let .markNotified(at):
                guard var item = byHandle[op.handle] else { continue }
                item.notify.lastNotifiedAt = at
                byHandle[op.handle] = item
            case .archiveItem:
                archived.insert(op.handle)
            case let .reserveWorkAttempt(attemptId, lane, day, slot):
                reserveCompactedAttempt(op, attemptId: attemptId, lane: lane, day: day, slot: slot, byHandle: &byHandle, accounting: &accounting)
            case let .completeWorkAttempt(attemptId, receipt, disposition, artifactRefs):
                completeCompactedAttempt(op, attemptId: attemptId, receipt: receipt, disposition: disposition, artifactRefs: artifactRefs,
                    byHandle: &byHandle, accounting: &accounting)
            case let .handOffWorkReceipt(reservationId):
                guard var item = byHandle[op.handle] else { continue }
                if let index = item.workAttempts.firstIndex(where: { $0.attemptId == reservationId }),
                   item.workAttempts[index].completedAt != nil {
                    item.workAttempts[index].receiptHandedOff = true
                }
                byHandle[op.handle] = item
            case let .setBlockedOn(handles):
                guard var item = byHandle[op.handle] else { continue }
                item.blockedOn = handles
                item.updatedAt = op.ts
                byHandle[op.handle] = item
            case let .setDeferUntil(until):
                guard var item = byHandle[op.handle] else { continue }
                item.deferUntil = (until?.isEmpty == true) ? nil : until
                item.updatedAt = op.ts
                byHandle[op.handle] = item
            case let .workLog(receipt):
                guard var item = byHandle[op.handle], var p = item.pursuit else { continue }
                Self.appendNoteCapped(&item, DeskNote(ts: op.ts, text: receipt))
                p.lastWorkedAt = op.ts
                item.pursuit = p
                item.updatedAt = op.ts
                byHandle[op.handle] = item
            case let .setContinuation(record):
                guard var item = byHandle[op.handle] else { continue }
                item.continuation = record
                byHandle[op.handle] = item
            }
        }
    }

    private static func recordEnding(_ item: DeskItem, op: DeskOp, outcome: String?, in items: inout [String: DeskItem]) {
        guard let lane = item.laneOf, let parent = items[lane], parent.isPursuit, !parent.status.isTerminal,
              parent.step?.causalWait == nil, parent.waitingOn == nil, parent.status != .blocked,
              !items.values.contains(where: { $0.laneOf == lane && !$0.status.isTerminal }) else { return }
        items[lane]?.pursuit?.ending = .init(handle: item.handle, opID: op.opId, sources: op.endingSources, outcome: outcome)
    }

    private static func reserveCompactedAttempt(_ op: DeskOp, attemptId: String, lane: DeskWorkAttempt.Lane, day: String, slot: String,
        byHandle: inout [String: DeskItem], accounting: inout DeskState) {
        guard var item = byHandle[op.handle] else { return }
        if lane == .pursuit, item.pursuit == nil { return }
        if !accounting.hasWorkSlot(handle: op.handle, id: attemptId),
           !item.workAttempts.contains(where: { $0.attemptId == attemptId }) {
            item.workAttempts.append(DeskWorkAttempt(
                attemptId: attemptId,
                lane: lane,
                day: day,
                slot: slot,
                reservedAt: op.ts
            ))
            accounting.chargeWorkSlot(handle: op.handle, day: day, id: attemptId)
        }
        item.updatedAt = op.ts
        byHandle[op.handle] = item
    }

    private static func completeCompactedAttempt(_ op: DeskOp, attemptId: String, receipt: String, disposition: DeskWorkDisposition?,
        artifactRefs: [String], byHandle: inout [String: DeskItem], accounting: inout DeskState) {
        guard var item = byHandle[op.handle],
              let index = item.workAttempts.firstIndex(where: { $0.attemptId == attemptId }) else { return }
        item.workAttempts[index].receipt = receipt
        item.workAttempts[index].completedAt = op.ts
        item.workAttempts[index].disposition = disposition
        item.workAttempts[index].artifactRefs = Array(artifactRefs.prefix(16))
        if disposition == .unstarted {
            accounting.releaseWorkSlot(handle: op.handle, day: item.workAttempts[index].day, id: attemptId)
        }
        Self.appendNoteCapped(&item, DeskNote(ts: op.ts, text: receipt))
        if var pursuit = item.pursuit, item.workAttempts[index].lane == .pursuit {
            if disposition != .unstarted { pursuit.lastWorkedAt = op.ts }
            item.pursuit = pursuit
        } else if disposition != .unstarted {
            item.cadence.lastRefreshAt = op.ts
            item.cadence.nextRefreshAt = Self.nextCadenceRefresh(after: op.ts, cadence: item.cadence)
        }
        item.updatedAt = op.ts
        byHandle[op.handle] = item
    }

    private static func retainCompactedState(revision: String, currentDay: String?, byHandle: [String: DeskItem],
        createOrder: [String], archived: Set<String>, accounting: DeskState) -> DeskState {
        let live = createOrder.compactMap { byHandle[$0] }.filter { !archived.contains($0.handle) }.map { item in
            var retained = item
            let settled = item.workAttempts.filter { $0.completedAt != nil && $0.receiptHandedOff }
            var recent = Set(settled.filter { $0.lane == .ownerCadence }.suffix(4).map(\.attemptId))
            recent.formUnion(settled.filter { $0.lane == .pursuit }.suffix(4).map(\.attemptId))
            if let satisfied = item.workAttempts.last(where: { $0.lane == .pursuit && $0.disposition == .goalSatisfied }) {
                recent.insert(satisfied.attemptId)
            }
            for attempt in settled where !recent.contains(attempt.attemptId)
                && attempt.lane == .pursuit && attempt.disposition != .unstarted {
                retained.pursuit?.retiredSessionsByDay[attempt.day, default: 0] += 1
            }
            retained.workAttempts.removeAll {
                $0.completedAt != nil && $0.receiptHandedOff && !recent.contains($0.attemptId)
                    && ($0.disposition != .unstarted || $0.day < (currentDay ?? ""))
            }
            return retained
        }
        let ordered = orderByAlias(live)
        let liveSlots = DeskState(items: ordered, generatedTs: revision).workSlotsByDay
        let workSlots: [String: [String: [String]]] = accounting.workSlotsByDay.reduce(into: [:]) { retained, row in
            let (day, handles) = row
            if let currentDay, day >= currentDay {
                retained[day] = handles
            } else {
                let live = handles.reduce(into: [String: [String]]()) { kept, entry in
                    let ids = entry.value.filter { liveSlots[day]?[entry.key]?.contains($0) == true }
                    if !ids.isEmpty { kept[entry.key] = ids }
                }
                if !live.isEmpty { retained[day] = live }
            }
        }
        return DeskState(items: ordered, generatedTs: revision, workSlotsByDay: workSlots)
    }

    static func aliasSeq(_ alias: String) -> Int {
        Int(alias.split(separator: ".").last.map(String.init) ?? "") ?? Int.max
    }

    static func orderByAlias(_ live: [DeskItem]) -> [DeskItem] {
        let liveHandles = Set(live.map { $0.handle })
        let byParent = Dictionary(grouping: live, by: { $0.parent ?? "" })
        var result: [DeskItem] = []
        var emitted: Set<String> = []

        func emit(_ items: [DeskItem]) {
            for item in items.sorted(by: { aliasSeq($0.alias) < aliasSeq($1.alias) }) {
                if emitted.contains(item.handle) { continue }
                result.append(item); emitted.insert(item.handle)
                emit(byParent[item.handle] ?? [])
            }
        }

        let roots = live.filter { item in
            guard let parent = item.parent else { return true }
            return !liveHandles.contains(parent)
        }
        emit(roots)
        for item in live where !emitted.contains(item.handle) {
            result.append(item); emitted.insert(item.handle)
        }
        return result
    }
    static func nextCadenceRefresh(after completedAt: String, cadence: Cadence) -> String? {
        guard let completed = DeskClock.parseISO(completedAt) else { return nil }
        let seconds: TimeInterval
        switch cadence.mode {
        case .daily:
            seconds = 24 * 60 * 60
        case .weekly:
            seconds = 7 * 24 * 60 * 60
        case .tick:
            seconds = cadence.interval.flatMap(DeskPage.parseDuration) ?? 2 * 60 * 60
        default:
            return cadence.nextRefreshAt
        }
        return DeskClock.nowISO(completed.addingTimeInterval(seconds))
    }


    public static let notesCap = 200

    public static let refsCap = 64

    static func appendNoteCapped(_ item: inout DeskItem, _ note: DeskNote) {
        item.notes.append(note)
        if item.notes.count > notesCap {
            item.notes.removeFirst(item.notes.count - notesCap)
        }
    }

    static func appendRefCapped(_ item: inout DeskItem, _ incoming: DeskRef) {
        var ref = incoming
        if case .step(var step) = ref.kind, let previous = item.step {
            step.preservePromises(of: previous)
            ref.kind = .step(step)
        }
        item.refs.append(ref)
        guard item.refs.count > refsCap else { return }
        let overflow = item.refs.count - refsCap
        func isTrackingRef(_ r: DeskRef) -> Bool {
            switch r.kind {
            case .ghPr, .ghIssue: return true
            default: return false
            }
        }
        let newestStep = item.refs.lastIndex { if case .step = $0.kind { return true }; return false }
        let victims = Set(
            item.refs.enumerated()
                .filter { !isTrackingRef($0.element) && $0.offset != newestStep }
                .sorted { a, b in
                    a.element.priority == b.element.priority
                        ? a.offset < b.offset
                        : a.element.priority > b.element.priority
                }
                .prefix(overflow)
                .map(\.offset)
        )
        item.refs = item.refs.enumerated().filter { !victims.contains($0.offset) }.map(\.element)
    }

}
