import Foundation
import SenseCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import MindCore
import DeskCore
import MacNerves
// Blueprint: | `TodaySource.swift` | Read Today sources with their gaps: the user's day with what they said they'd do, what they are counting on with what ended or broke it, and the agent's own day; what waits on the user is the waiting list's own section |

struct TodaySource: Sendable, Equatable {
    var input: [String: JSONValue] = [:]
    var keys: [String: JSONValue] = [:]
    var lever: PartFace.Section?
    var owed = false
    var unavailable: [String] = []
    var remedies: [String] = []
    var readingSources: [String: [String]] = [:]
    var deadline: Date?
    var endingNotes: [String: Matter] = [:]
    var matters: [String: String] = [:]
    var pieces: [Piece] = []
    var ended: [String: Ended] = [:]

    static func day(_ engine: NativeAgentEngine) async -> Self {
        let day = await TodayDay.read(dataRoot: engine.dataRoot)
        var source = Self()
        func row(_ event: DayAgenda.Occurrence) -> JSONValue {
            let facts = event.facts
            return .object(["key": .string("day:event:" + event.id), "title": .string(TodayWords.line(facts.title, limit: 120)),
                "at": facts.start.map { .double($0.timeIntervalSince1970) } ?? .null, "allDay": .bool(facts.allDay),
                "phase": .string(event.phase.rawValue), "place": facts.place.map(JSONValue.string) ?? .null])
        }
        source.deadline = [day.events?.deadline, day.reminders?.deadline].compactMap(\.self).min()
        source.input["day"] = .object(["events": .array(day.events?.scheduled.map(row) ?? []),
            "leading": .int(Int64(day.events?.leadingCount ?? 0)), "closed": .array(day.events?.closed.map(row) ?? []),
            "reminders": .array(day.reminders?.rows ?? []),
            "overdue": .int(Int64(day.reminders?.overdue ?? 0)), "readable": .bool(day.events != nil || day.reminders != nil)])
        source.unavailable = day.gaps
        source.remedies = day.remedies
        return source
    }

    static func plans(_ engine: NativeAgentEngine) async -> Self {
        var source = Self()
        let now = Date(), calendar = Calendar.autoupdatingCurrent
        do {
            source.input["plans"] = .array(try await engine.memory.todayPlans(now, calendar: calendar).map { plan in
                let key = "plan:" + plan.id, came = plan.ended ?? plan.broke
                let event = plan.due == nil ? plan.statement : plan.words
                let time = plan.ended?.at ?? plan.due.flatMap { $0.allDay ? nil : $0.at }
                if let open = [came?.open, plan.said].compactMap(\.self).first(where: PartFace.isLink) { source.keys[key] = .object(["open": .string(open)]) }
                let waits = plan.move.flatMap { $0.lowercased() == "user" ? nil : "Waiting on " + TodayWords.line($0, limit: 60) }
                return .object(["key": .string(key), "title": .string(TodayWords.line(WorkOverviewRead.safe(event), limit: 200)),
                    "at": time.map { .double($0.timeIntervalSince1970) } ?? .null, "allDay": .bool(plan.ended == nil && plan.due?.allDay == true),
                    "dated": .bool(plan.ended != nil || plan.due.map { calendar.isDate($0.at, inSameDayAs: now) } == true),
                    "state": .string(plan.ended != nil ? "ended" : plan.broke != nil ? "broken" : "open"),
                    "said": .string(came.map { Self.came($0, breaks: plan.ended == nil, now: now, calendar: calendar) }
                        ?? [plan.due == nil ? waits : nil, said(plan.saidAt, now: now, calendar: calendar)].compactMap(\.self).joined(separator: " · "))])
            })
        } catch {
            source.input["plans"] = .array([])
            source.unavailable.append("I can't read what you said you'd do or are counting on: " + error.localizedDescription)
        }
        return source
    }

    private static func came(_ ending: MemoryEnding, breaks: Bool, now: Date, calendar: Calendar) -> String {
        let hour = calendar.component(.hour, from: ending.at)
        let part = hour < 12 ? "morning" : hour < 17 ? "afternoon" : hour < 21 ? "evening" : "night"
        let style = Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).day().month(.wide)
        let when = calendar.isDate(ending.at, inSameDayAs: now) ? part == "night" ? "tonight" : "this " + part
            : calendar.isDateInYesterday(ending.at) ? "yesterday" : "on " + ending.at.formatted(style)
        let quote = TodayWords.line(WorkOverviewRead.safe(ending.words), limit: 160)
        let who = ending.who.map { TodayWords.line(WorkOverviewRead.safe($0), limit: 60) + ": " } ?? ""
        let told = breaks ? "This changed \(when)" : TodayWords.capitalizedFirst(when)
        return "\(told) · \(who)\u{201C}\(quote)\u{201D}"
    }

    private static func said(_ at: Date?, now: Date, calendar: Calendar) -> String? {
        guard let at else { return nil }
        if calendar.isDate(at, inSameDayAs: now) { return "Added today" }
        if calendar.isDateInYesterday(at) { return "Added yesterday" }
        let style = Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone)
        let near = now.timeIntervalSince(at) < 6 * 86_400
        return "Added on " + at.formatted(near ? style.weekday(.wide) : style.day().month(.wide))
    }

    static func waiting(_ engine: NativeAgentEngine) async -> Self {
        var list = await engine.waiting.current().face
        var source = Self()
        source.unavailable = list.unavailable
        list.isRead = list.isWhole
        list.unavailable.removeAll()
        source.input["waiting"] = list.facts
        source.readingSources = list.readingSources
        source.lever = list.section(id: "waiting-for-you", title: "Waiting for you")
        source.owed = source.lever != nil
        return source
    }

    static func trials(_ engine: NativeAgentEngine) async -> Self {
        var source = Self()
        let read = Result { try TrialLevers.read(dataRoot: engine.dataRoot) }
        source.lever = TrialLevers.section(read, now: Date()) { expiry in
            source.deadline = min(source.deadline ?? expiry, expiry)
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
            if kept.unreadable { source.unavailable.append("Some saved moments could not be read.") }
            source.input["moments"] = .object(["state": .string(kept.unreadable ? "partial" : "available"), "rows": .array(moments),
                "total": .int(Int64(kept.total)), "firstAt": kept.firstAt.map(JSONValue.double) ?? .null])
        } catch {
            source.unavailable.append(error.localizedDescription)
            source.input["moments"] = .object(["state": .string("unavailable"), "reason": .string("I couldn't read my saved moments.")])
        }
        return source
    }

    static func dream(_ engine: NativeAgentEngine) async -> Self {
        var source = Self(), unavailable = false
        let now = Date(), calendar = Calendar.autoupdatingCurrent
        do {
            _ = try await engine.cognitionView.dreamEnabled()
            if let entry = try await DreamDiary(dataRoot: engine.dataRoot).entries(limit: 1).first {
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
                        source.input["dream"] = .object(["state": .string("unavailable"), "reason": .string("I couldn't read my dream.")])
                    }
                } else if NativeTimestampFormat.parseTrimmedISO8601FractionalFirst(entry.modifiedAt) == nil {
                    unavailable = true
                    source.unavailable.append("Dream time unavailable.")
                    source.input["dream"] = .object(["state": .string("unavailable"), "reason": .string("I couldn't read my dream.")])
                } else { source.input["dream"] = .object(["state": .string("empty")]) }
            } else { source.input["dream"] = .object(["state": .string("empty")]) }
        } catch {
            source.unavailable.append(error.localizedDescription)
            source.input["dream"] = .object(["state": .string("unavailable"), "reason": .string("I couldn't read my dream.")])
        }
        return source
    }

    static func schedule(_ engine: NativeAgentEngine) async -> Self {
        var source = Self()
        var reading = await engine.nextNightReading()
        if reading["state"] == .string("unavailable") {
            source.unavailable.append(reading["reason"]?.stringValue ?? "Night schedule unavailable.")
            reading["reason"] = .string("I couldn't check my next night reading.")
        }
        if var dream = reading["dream"]?.objectValue, dream["state"] == .string("unavailable") {
            source.unavailable.append(dream["reason"]?.stringValue ?? "Dream setting unavailable.")
            dream["reason"] = .string("I couldn't check whether dreams are on.")
            reading["dream"] = .object(dream)
        }
        source.input["nextDream"] = .object(reading)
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
        } else if engine.cognition == nil {
            source.unavailable.append("Direction unavailable while cognition is offline.")
            source.input["toward"] = .object(["state": .string("unavailable")])
        } else { source.input["toward"] = .object(["state": .string("empty")]) }
        return source
    }

    static func intentions(_ engine: NativeAgentEngine) async -> Self {
        var source = Self()
        let now = Date(), calendar = Calendar.autoupdatingCurrent
        do {
            let state = try await engine.desk.store.liveState()
            let times: [String: OneClock.Time]
            do { times = try await OneClock.at(engine.dataRoot).queueTimes() }
            catch {
                times = [:]
                source.unavailable.append("I can’t check what’s still due. " + error.localizedDescription)
            }
            let horizon = now.addingTimeInterval(7 * 86_400)
            let intentions = MyQueue.entries(state).compactMap { entry -> JSONValue? in
                guard entry.step.canRun, !MyQueue.isOver(entry, at: now) else { return nil }
                let item = entry.item
                let cause = MyQueue.timeDeclaration(for: entry)
                let time = times[cause?.id ?? MyQueueReady.time(item.handle)]
                let stamp = cause?.declarationStamp ?? MyQueueReady.stamp(item)
                let matches = time?.declarationStamp == nil || time?.declarationStamp == stamp
                let owed = matches ? time?.owed?.min() : nil
                var next: Date?
                switch item.nextMove.when {
                case .at(let at)?: next = at
                case .every?: next = IntentionClock.next(entry.step, after: now)
                default: next = cause?.next
                }
                if let at = next, at < now || MyQueue.until(entry).endsAt.map({ at >= $0 }) == true { next = nil }
                guard let date = owed ?? next, date <= horizon else { return nil }
                if let next { source.deadline = min(source.deadline ?? next, next) }
                let key = "intention:" + item.handle
                var when = shown(date, now: now, calendar: calendar)
                if owed != nil {
                    when = "Still due " + when
                    if let next { when += " · Next " + shown(next, now: now, calendar: calendar) }
                }
                return .object(["key": .string(key), "at": .double(date.timeIntervalSince1970),
                    "time": .string(when), "title": .string(TodayWords.withoutIDs(TodayWords.spoken(entry.step.words, limit: 60)))])
            }
            source.input["intentions"] = .object(["state": .string("available"), "rows": .array(intentions)])
            source.ended = Dictionary(state.items.compactMap { item in Ended(item).map { (item.handle, $0) } }, uniquingKeysWith: { first, _ in first })
            var own: [JSONValue] = []
            for item in state.items where item.isPursuit {
                do {
                    if let piece = try await Piece.finished(item, root: engine.dataRoot) {
                        source.pieces.append(piece)
                        continue
                    }
                } catch {
                    source.unavailable.append("I couldn’t check the result of “" + item.plainTitle + "”. " + error.localizedDescription)
                }
                if let row = source.own(item, dataRoot: engine.dataRoot, including: { calendar.isDate($0, inSameDayAs: now) }) {
                    own.append(row)
                }
            }
            source.input["own"] = .array(own)
        } catch {
            source.unavailable.append("I can't read my intentions right now: " + error.localizedDescription)
            source.input["intentions"] = .object(["state": .string("unavailable"), "reason": .string("I couldn't read my intentions.")])
            source.input["own"] = .array([])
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
