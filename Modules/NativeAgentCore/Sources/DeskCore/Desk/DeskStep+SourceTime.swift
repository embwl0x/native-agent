import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `DeskStep+SourceTime.swift` | The Calendar occurrence or Reminder behind one resolved time, its last reading and the locked move or release of that step |

extension DeskStep {
    package struct SourceTime: Equatable, Sendable {
        package enum Edge: String, CaseIterable, Sendable { case start, end, due }
        package struct Request: Equatable, Sendable {
            package let edge: Edge
            package let id: String
            package let minutes: Int
            package let occurrence: Date?

            package init?(_ value: JSONValue?) {
                guard let fields = value?.objectValue,
                      let edge = Edge.allCases.first(where: { fields[$0.rawValue] != nil }),
                      Set(fields.keys).isSubset(of: [edge.rawValue, "minutes", "occurrence"]),
                      let id = fields[edge.rawValue]?.stringValue?.trimmedNonEmpty,
                      let minutes = (fields["minutes"] ?? .int(0)).exactIntegerValue else { return nil }
                self.edge = edge
                self.id = id
                self.minutes = minutes
                occurrence = fields["occurrence"]?.stringValue.flatMap(DeskClock.parseISO)
                if fields["occurrence"] != nil && occurrence == nil { return nil }
            }
        }

        package static let form = "{start:eventID, minutes:-30} (or end, due:reminderID, occurrence:start_at or due_at for repeats, days from local midnight)"
        package let edge: Edge
        package let id: String
        package let minutes: Int
        package let occurrence: String?
        package let external: String?
        package var calendar: String
        package var title: String
        package var day: String?
        package var saved: Date
        package var stale = false
        package var lost: String?
        package var released = false

        package init(_ request: Request, occurrence: String?, external: String?, calendar: String, title: String, day: String?, saved: Date) {
            edge = request.edge
            id = request.id
            minutes = request.minutes
            self.occurrence = occurrence
            self.external = external
            self.calendar = calendar
            self.title = title
            self.day = day
            self.saved = saved
        }

        func follows(_ other: Self) -> Bool {
            edge == other.edge && minutes == other.minutes && id == other.id && (edge == .due || occurrence == other.occurrence)
        }

        package func time(from base: Date) -> Date? {
            let date = base.addingTimeInterval(Double(minutes) * 60)
            guard (try? SchedulerJobNormalizer.checkedEpoch(date.timeIntervalSince1970)) != nil else { return nil }
            return date
        }

        package func reason(named: Bool = false) -> String {
            let source = edge == .due ? "reminder" : "event"
            let name = named && !title.isEmpty ? "“" + title + "”" : "the " + source
            if let lost { return "\(name) \(lost)" }
            let offset = minutes == 0 ? "when " : "\(minutes.magnitude) min " + (minutes < 0 ? "before " : "after ")
            let verb = switch edge { case .start: "starts"; case .end: "ends"; case .due: "is due" }
            let date = day.map { " (start of \($0))" } ?? ""
            let age = stale ? " · unverified, saved " + saved.formatted(.relative(presentation: .numeric)) : ""
            return offset + name + " " + verb + date + age
        }

        init?(_ value: JSONValue) {
            guard let fields = value.objectValue,
                  let edge = fields["edge"]?.stringValue.flatMap(Edge.init(rawValue:)),
                  let id = fields["id"]?.stringValue?.trimmedNonEmpty, let minutes = fields["minutes"]?.exactIntegerValue,
                  let calendar = fields["calendar"]?.stringValue?.trimmedNonEmpty, let title = fields["title"]?.stringValue,
                  let saved = fields["saved"]?.stringValue.flatMap(DeskClock.parseISO),
                  DeskJSON.optionalStringsAreValid(fields, keys: ["occurrence", "external", "day", "lost"]),
                  let stale = fields["stale"]?.boolValue, let released = fields["released"]?.boolValue else { return nil }
            self.edge = edge
            self.id = id
            self.minutes = minutes
            self.calendar = calendar
            self.title = title
            self.saved = saved
            self.stale = stale
            self.released = released
            occurrence = fields["occurrence"]?.stringValue
            external = fields["external"]?.stringValue
            day = fields["day"]?.stringValue
            lost = fields["lost"]?.stringValue
            if let day, DeskClock.parseDay(day) == nil { return nil }
            if let occurrence, !DeskClock.isParseableDate(occurrence) { return nil }
            if lost != nil && (stale || !released) { return nil }
        }

        var json: JSONValue {
            var fields: [String: JSONValue] = ["edge": .string(edge.rawValue), "id": .string(id), "minutes": .int(Int64(minutes)),
                "calendar": .string(calendar), "title": .string(title), "saved": .string(NativeTimestampFormat.plainZulu(saved)),
                "stale": .bool(stale), "released": .bool(released)]
            fields["occurrence"] = occurrence.map(JSONValue.string)
            fields["external"] = external.map(JSONValue.string)
            fields["day"] = day.map(JSONValue.string)
            fields["lost"] = lost.map(JSONValue.string)
            return .object(fields)
        }
    }

    package var following: SourceTime? { causalWait == nil ? sourceTime : causalWait?.sourceTime }

    package var pendingSources: [Int: SourceTime] {
        let sources = causalWait?.sources ?? (sourceTime.map { [0: $0] } ?? [:])
        return sources.filter { !$0.value.released && $0.value.lost == nil }
    }

    package var followedTime: Date? {
        if let wait = causalWait {
            return wait.trigger.time
        }
        if case .at(let date)? = MyQueue.When(when) { return date }
        return nil
    }

    package var timeSummary: String? {
        guard let source = following, let date = followedTime else { return nil }
        return date.formatted(date: .abbreviated, time: .shortened) + " · " + source.reason(named: true)
    }

    package mutating func resolve(_ source: SourceTime, at date: Date, index: Int) {
        if var wait = causalWait {
            wait.sources[index] = source
            var choices = wait.trigger.choices
            choices[index] = .at(date)
            wait.trigger = choices.count == 1 ? choices[0] : .first(choices)
            causalWait = wait
        } else {
            sourceTime = source
            when = MyQueue.When.at(date).stored
            if source.lost != nil {
                action = nil
                say = nil
                actionRequested = nil
                sayRequested = nil
                quietReport = false
            }
        }
    }
}

extension MyQueue {
    package static func reviseTimes(_ changes: [(DeskItem, DeskStep)], store: DeskStore, revision: UInt64? = nil) async throws {
        guard !changes.isEmpty else { return }
        try await DurableFiles.withFileLock(store.opsPath) {
            let held = try await store.readHeldUnlocked()
            if let revision, DeskStore.currentRevision != revision { throw Superseded() }
            var ops: [DeskOp] = []
            for (seen, var step) in changes {
                guard let item = held.now.items.first(where: { $0.handle == seen.handle }), item == seen, carries(item) else { continue }
                if case .at? = step.causalWait?.trigger, step.causalWait?.trigger != item.step?.causalWait?.trigger {
                    step.causalWait?.since = DeskClock.commitStamp(notBefore: held.feed.maxCommittedTs)
                }
                let op = DeskOp(handle: item.handle, body: .addRef(ref: DeskRef(kind: .step(step))))
                try DeskStore.validatePursuitInvariants(op, in: held.now, viaGenericPath: false)
                ops.append(op)
            }
            if !ops.isEmpty { try await store.commitUnlocked(ops, feed: held.feed) }
        }
    }
}
