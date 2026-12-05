import Foundation
import SenseCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import MindCore
import DeskCore
import MacNerves
// Blueprint: | `TodaySource.swift` | Read distinct Today sources and retain their gaps and destinations |

/// A source's finished facts and destinations; a failed source carries its own gap beside its healthy siblings.
struct TodaySource: Sendable, Equatable {
    var input: [String: JSONValue] = [:]
    var keys: [String: JSONValue] = [:]
    var levers: [PartFace.Row] = []
    var keyed: [PartFace.Row] = []
    var trials: PartFace.Section?
    var owed = false
    var approvalCount: Int?
    var waitingCount: Int?
    var waitingKinds: [WorkOverviewReference.Kind: Int]?
    var phoneWaiting = false
    var phoneKnown = false
    var unavailable: [String] = []
    var deadline: Date?

    static func approvals(_ engine: NativeAgentEngine) async -> Self {
        var source = Self()
        do {
            let rows = try await SwiftNativeApprovalInbox(root: engine.dataRoot).list(filter: .all)
            let approvals = WorkOverviewRead.waitingApprovals(rows)
            source.approvalCount = approvals.count
            // Each decision carries its Inbox row's own answers; unread answers keep their cause beside the decision.
            var answers: [String: [PartFace.Action]] = [:], answersIssue: String?
            do { answers = try await engine.inboxAnswers() }
            catch {
                let issue = "Answers could not be read: " + error.localizedDescription
                answersIssue = issue
                source.unavailable.append(issue)
            }
            source.levers = approvals.map { approval in
                let matter = approval.matter(dataRoot: engine.dataRoot)
                return PartFace.Row(id: "approval:" + approval.id, title: matter.title,
                    detail: answersIssue.map { TodayWords.line(matter.summary) + " · " + $0 } ?? TodayWords.line(matter.summary),
                    tone: .attention, open: "approval:" + approval.id, actions: answers[approval.id])
            }
            source.owed = !approvals.isEmpty
        } catch {
            source.unavailable.append("Approvals source unavailable: " + error.localizedDescription)
            source.owed = true
        }
        let pendingApprovals = source.levers.map { approval -> JSONValue in
            let key = "ahead:" + approval.id
            source.keys[key] = .object(["open": .string(approval.id)])
            return .object(["key": .string(key), "title": .string(approval.title)])
        }
        source.input["pendingApprovals"] = .array(pendingApprovals)
        return source
    }

    static func notes(_ engine: NativeAgentEngine) async -> Self {
        var source = Self()
        let now = Date(), calendar = Calendar.autoupdatingCurrent
        do {
            let forPerson = ForPerson.at(engine.dataRoot)
            let items = try await forPerson.inbox()
            var decided: [String: (kind: String, count: Int?)] = [:]
            var failedIDs: Set<String> = []
            var closedDeliveryRepairs: [String: String] = [:]
            for matter in try await forPerson.matters() {
                if matter.face?.row?.tone == .failed { failedIDs.insert(matter.id) }
                if matter.face?.from == "attention.delivery", let phase = matter.owes["repair"]?.phase, phase.isSettled {
                    closedDeliveryRepairs[matter.id] = phase == .accepted ? "Delivery repaired" : "Delivery repair closed"
                }
                guard let kind = BodyDecidedRow.kind(of: matter) else { continue }
                let count = matter.face?.row?.value.flatMap { Int($0) }
                decided[matter.id] = (kind: kind, count: count.flatMap { $0 > 0 ? $0 : nil })
            }
            source.input["sourceStates"] = .object(["notes": .string(items.isEmpty ? "empty" : "available")])
            let asks = items.filter { $0.requiresOwnerInput && !$0.hasLinkedApproval }.sorted { $0.created_at > $1.created_at }
            // Each request carries its Inbox row's own answers; unread answers keep their cause beside the request.
            var answers: [String: [PartFace.Action]] = [:], answersIssue: String?
            do { answers = try await engine.inboxAnswers() }
            catch {
                let issue = "Answers could not be read: " + error.localizedDescription
                answersIssue = issue
                source.unavailable.append(issue)
            }
            let waiting = asks.map { item -> JSONValue in
                source.keys["card:" + item.id] = .object(["open": .string("card:" + item.id)])
                if let actions = answers[item.id] { source.keyed.append(PartFace.Row(id: "card:" + item.id, title: item.title, actions: actions)) }
                let detail = answersIssue.map { TodayWords.line(item.summary) + " · " + $0 } ?? TodayWords.line(item.summary)
                return .object(["id": .string("card:" + item.id), "title": .string(item.title), "detail": .string(detail)])
            }
            let notes = items.filter { $0.isActivityPending && !$0.isSystemLane }.compactMap { item -> JSONValue? in
                if let at = NativeTimestampFormat.parseTrimmedISO8601FractionalFirst(item.created_at) {
                    let key = "inbox:" + item.id
                    // Only native owner job identity may bind a folded group.
                    let job = item.relatedDelegationID.flatMap { $0.isEmpty ? nil : $0 }
                    let decision = decided[item.id]
                    let closedRepairTitle = closedDeliveryRepairs[item.id]
                    if decision != nil, decision?.count == nil { source.unavailable.append("Decision count unreadable: " + item.id) }
                    source.keys[key] = .object(["open": .string("card:" + item.id)])
                    return .object(["key": .string(key), "at": .double(at.timeIntervalSince1970), "today": .bool(calendar.isDate(at, inSameDayAs: now)),
                        "source": .string(item.source), "title": .string(closedRepairTitle ?? TodayWords.withoutIDs(TodayWords.line(item.title,limit:90))),
                        "summary": .string(TodayWords.withoutIDs(TodayWords.firstSentence(item.summary))), "job": job.map(JSONValue.string) ?? .null,
                        "kind": decision.map { JSONValue.string($0.kind) } ?? .null,
                        "decisions": decision?.count.map { JSONValue.int(Int64($0)) } ?? .null,
                        "failed": .bool(closedRepairTitle == nil && (item.severity == "critical" || failedIDs.contains(item.id)))])
                }
                source.unavailable.append("Note time unavailable: " + item.id)
                return nil
            }
            source.input["waitingRows"] = .array(waiting)
            source.input["notes"] = .array(notes)
            source.owed = !waiting.isEmpty
        } catch {
            source.input["sourceStates"] = .object(["notes": .string("unavailable")])
            source.input["waitingRows"] = .array([])
            source.input["notes"] = .array([])
            source.unavailable.append("Notes source unavailable: " + error.localizedDescription)
            source.owed = true
        }
        return source
    }

    static func waiting(_ engine: NativeAgentEngine) async -> Self {
        var source = Self()
        let state = await MainActor.run {
            (standing: engine.sync.standing, waitingCount: engine.desk.ownerWaitingCount, waitingKinds: engine.desk.ownerWaitingKinds)
        }
        source.waitingCount = state.waitingCount
        source.waitingKinds = state.waitingKinds
        source.phoneKnown = state.standing != nil
        if let phone = state.standing?.waitingLine {
            source.levers = [PartFace.Row(id: "phone", title: phone, tone: .attention, open: "page:pairing")]
            source.phoneWaiting = true
        }
        source.owed = source.phoneWaiting
        return source
    }

    static func trials(_ engine: NativeAgentEngine) async -> Self {
        var source = Self()
        let name = await engine.persona.displayName
        let read = Result { try TrialLevers.read(dataRoot: engine.dataRoot) }
        source.trials = TrialLevers.section(read, agent: name.isEmpty ? "The agent" : String(name.prefix(40)), now: Date())
        return source
    }

    static func thinking(_ engine: NativeAgentEngine) async -> Self {
        var source = Self()
        let now = Date()
        do {
            let thinking = try await TurnTraceThinkingReader.shared.read(dataRoot: engine.dataRoot, now: now)
            func counts(_ value: TurnTraceThinkingReader.Counts) -> JSONValue {
                .object(["calls": .int(Int64(value.calls)), "turns": .int(Int64(value.turns))])
            }
            source.input["thinking"] = .object(["state": .string("available"),
                "today": counts(thinking.today), "week": counts(thinking.week)])
        } catch {
            source.unavailable.append("Thinking source unavailable: " + error.localizedDescription)
            source.input["thinking"] = .object(["state": .string("unavailable"), "reason": .string(error.localizedDescription)])
        }
        return source
    }

    static func moments(_ engine: NativeAgentEngine) async -> Self {
        var source = Self()
        let now = Date(), calendar = Calendar.autoupdatingCurrent
        do {
            let kept = try await engine.memory.todayMoments(now, calendar: calendar)
            let moments: [JSONValue] = kept.rows.map { record in
                .object(["key": .string("moment:" + record.id), "at": .double(record.at),
                         "quote": .string(TodayWords.bounded(record.text, limit: 200))])
            }
            source.input["moments"] = .object(["state": .string(kept.unreadable ? "partial" : "available"), "rows": .array(moments),
                "total": .int(Int64(kept.total)), "firstAt": kept.firstAt.map(JSONValue.double) ?? .null])
        } catch {
            source.input["moments"] = .object(["state": .string("unavailable"), "reason": .string(error.localizedDescription)])
        }
        return source
    }

    static func dream(_ engine: NativeAgentEngine) async -> Self {
        var source = Self(), unavailable = false
        let now = Date(), calendar = Calendar.autoupdatingCurrent
        do {
            let enabled = try await engine.cognitionView.dreamEnabled()
            let diary = try await engine.cognitionView.readDreamDiary(limit: 1, enabled: enabled)
            if (diary.unreadableEntries ?? 0) > 0 {
                unavailable = true
                source.unavailable.append("Dream diary has unreadable entries.")
            }
            if let entry = diary.entries.first {
                let markdown = entry.text
                if markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    unavailable = true
                    source.unavailable.append("Dream entry is empty.")
                }
                if let at = NativeTimestampFormat.parseTrimmedISO8601FractionalFirst(entry.modifiedAt), calendar.isDate(at, inSameDayAs: now) {
                    if let digest = TodayDreamDigest.parse(markdown) {
                        source.input["dream"] = .object(["state": .string(unavailable ? "partial" : "available"),
                            "title": .string(digest.title), "mood": .string(digest.mood), "at": .double(at.timeIntervalSince1970)])
                        source.keys["dream"] = .object(["open": .string("dream:" + entry.date)])
                    } else {
                        unavailable = true
                        source.unavailable.append("Dream title unavailable.")
                        source.input["dream"] = .object(["state": .string("unavailable"), "reason": .string("Dream title unavailable.")])
                    }
                } else if NativeTimestampFormat.parseTrimmedISO8601FractionalFirst(entry.modifiedAt) == nil {
                    unavailable = true
                    source.input["dream"] = .object(["state":.string("unavailable"),"reason":.string("Dream time unavailable.")])
                } else { source.input["dream"] = .object(["state": .string("empty")]) }
            } else { source.input["dream"] = .object(["state": .string("empty")]) }
        } catch {
            source.input["dream"] = .object(["state": .string("unavailable"), "reason": .string(error.localizedDescription)])
        }
        return source
    }

    static func schedule(_ engine: NativeAgentEngine) async -> Self {
        var source = Self()
        let reading = await engine.nextNightReading()
        source.input["nextDream"] = .object(reading)
        if reading["state"] == .string("unavailable"), let reason = reading["reason"]?.stringValue {
            source.unavailable.append(reason)
        }
        return source
    }

    static func toward(_ engine: NativeAgentEngine) async -> Self {
        var source = Self()
        let now = Date(), calendar = Calendar.autoupdatingCurrent
        let toward = await engine.cognitionView.towardRead()
        if let toward, let startedAt = toward.peerStartedAt {
            let start = startedAt.formatted(Date.FormatStyle(
                date: .abbreviated, time: .shortened, calendar: calendar, timeZone: calendar.timeZone
            ))
            source.input["toward"] = .object(["state": .string("available"), "sourceKind": .string(toward.sourceKind.rawValue),
                "label": .string(TodayWords.line(toward.displayLabel)), "started": .string(start),
                "at": .double(startedAt.timeIntervalSince1970)])
        } else if let toward, let dueAt = toward.dueAt {
            let weekday=dueAt.formatted(Date.FormatStyle(calendar:calendar,timeZone:calendar.timeZone).weekday(.wide))
            source.input["toward"] = .object(["state": .string("available"), "sourceKind": .string(toward.sourceKind.rawValue),
                "label": .string(TodayWords.line(toward.displayLabel)),
                "past": .bool(dueAt <= now), "hour": .int(Int64(calendar.component(.hour, from: dueAt))),
                "today": .bool(calendar.isDate(dueAt, inSameDayAs: now)), "tomorrow": .bool(calendar.isDateInTomorrow(dueAt)),
                "weekday": .string(weekday), "at": .double(dueAt.timeIntervalSince1970)])
        } else { source.input["toward"] = .object(["state":.string(engine.cognition == nil ? "unavailable" : "empty")]) }
        return source
    }

    static func intentions(_ engine: NativeAgentEngine) async -> Self {
        var source = Self()
        let now = Date(), calendar = Calendar.autoupdatingCurrent
        do {
            let state = try await engine.desk.store.liveState()
            let horizon = now.addingTimeInterval(7 * 86_400)
            let intentions = MyQueue.entries(state).compactMap { entry -> JSONValue? in
                guard entry.step.status != "stopped", !MyQueue.isOver(entry, at: now) else { return nil }
                let next: Date?
                guard let condition = MyQueue.when(entry) else { return nil }
                switch condition {
                case .at(let at): next = at
                case .every: next = IntentionClock.next(entry.step, after: now)
                default: next = nil
                }
                guard let next, next >= now, next <= horizon,
                      MyQueue.until(entry).endsAt.map({ next < $0 }) ?? true else { return nil }
                source.deadline = min(source.deadline ?? next, next)
                let key = "intention:" + entry.item.handle
                return .object(["key": .string(key), "at": .double(next.timeIntervalSince1970),
                    "time": .string(shown(next, now: now, calendar: calendar)), "words": .string(entry.step.words),
                    "title": .string(TodayWords.spoken(entry.step.words, limit: 60))])
            }
            source.input["intentions"] = .object(["state": .string("available"), "rows": .array(intentions)])
        } catch {
            source.unavailable.append("Intentions source unavailable: " + error.localizedDescription)
            source.input["intentions"] = .object(["state": .string("unavailable"), "reason": .string(error.localizedDescription)])
        }
        return source
    }

    private static func shown(_ date: Date, now: Date, calendar: Calendar) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = calendar.timeZone
        format.dateFormat = calendar.isDate(date, inSameDayAs: now) ? "'at' HH:mm" : "EEE MMM d 'at' HH:mm"
        return format.string(from: date)
    }

}
