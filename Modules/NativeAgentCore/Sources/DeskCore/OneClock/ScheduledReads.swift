import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ScheduledReads.swift` | Durable watch and scan declarations, source delivery, cancellation and saved baselines |

public enum ScheduledReads {
    static let owners: [String: String] = ["connector_action": "watch", "proactive_scan": "scan"]
    package static let remindersRecipeID = "local_reminders_watch"
    package static let calendarRecipeID = "local_calendar_watch"
    package static let calendarAction = "calendar.upcoming"
    private static let changeActions = [
        "watch:" + remindersRecipeID: "reminders.query",
        "watch:" + calendarRecipeID: calendarAction,
    ]
    private static let onChange = "on_change"
    private static let redeclare = " Use schedule.create with a fresh ID to redeclare the watch or scan."

    public static func create(_ input: [String: JSONValue], dataRoot: URL, parts: @escaping AppActionBinding.PartLookup, now: Date = Date()) async throws -> JSONValue {
        let kind = input["kind"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        var payload: [String: JSONValue]
        switch input["payload"] {
        case .object(let fields)?: payload = fields
        case nil, .null?: payload = [:]
        default: throw TriggerSchedulerError.schedulerInvalid("payload must be an object", path: "$.payload")
        }
        try SchedulerJobNormalizer.validatePayload(kind: kind, payload: payload)
        guard let owner = owners[kind] else { throw TriggerSchedulerError.schedulerInvalid("kind is unsupported", path: "$.kind") }
        if kind == "connector_action" {
            let action = payload["actionId"]?.stringValue ?? ""
            let read = payload["input"]?.objectValue ?? [:]
            if let refusal = SchedulerJobNormalizer.watchRefusal(action: action, input: read, turn: nil, parts: parts) {
                throw TriggerSchedulerError.schedulerInvalid(refusal, path: "$.payload.actionId")
            }
            payload = ["actionId": .string(action), "input": .object(read)]
        } else {
            payload = try ProactiveScanArguments(payload).payload
        }
        let named = input["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard named.count <= 160 else { throw TriggerSchedulerError.schedulerInvalid("name must be at most 160 characters", path: "$.name") }
        payload["name"] = .string(named.isEmpty ? (kind == "proactive_scan" ? "Proactive scan" : "Watch " + (payload["actionId"]?.stringValue ?? "")) : named)
        let key = input["id"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let id = clockID(key.isEmpty ? UUID().uuidString.lowercased() : key, owner: owner)
        let zone = TimeZone.current
        let when = try timing(input, now: now, zone: zone, admitsSource: admitsSource(id, payload: payload))
        let clock = OneClock.at(dataRoot)
        let made = UUID().uuidString.lowercased()
        payload["made"] = .string(made)
        var time = OneClock.Time(id: id, rhythm: when.rhythm, next: when.next, zone: zone, payload: .object(payload))
        if when.sourceDriven { time.sourceDriven = true }
        let accepted = try await clock.declare(time, creating: true)
        let savedPayload = try checkedPayload(accepted)
        var receipt: [String: JSONValue] = ["status": .string("completed"), "read": row(accepted, payload: .success(savedPayload))]
        if owner == "watch" {
            do {
                receipt["baseline"] = .string(try await baseline(id, made: made, clock: clock))
            } catch {
                receipt["baseline"] = .string("Unknown: the watch was saved, but its baseline could not be verified. \(error.localizedDescription)")
            }
        }
        return .object(receipt)
    }

    private static func baseline(_ id: String, made: String, clock: OneClock) async throws -> String {
        guard try await clock.deliverNow(id, when: { $0.payload?.objectValue?["made"] == .string(made) }) else {
            return "Unknown: no delivery was admitted for this watch binding. The first completed read takes the baseline."
        }
        guard let current = try await clock.times(owner: "watch").first(where: { $0.id == id }),
              current.payload?.objectValue?["made"] == .string(made) else {
            return "Unknown: the original watch binding is no longer pending."
        }
        guard let seen = try checkedPayload(current)["seen"]?.arrayValue else {
            return "Unknown: no baseline was saved for \(id). The first completed read takes the baseline."
        }
        let observed = seen.filter { $0.stringValue?.hasPrefix("id:") != true }.count
        return "Observed: the saved baseline contains \(observed) observation\(observed == 1 ? "" : "s")."
    }

    package static func deliverEventKitWatch(_ recipeID: String, dataRoot: URL, signalledAt: ContinuousClock.Instant) async throws {
        try await OneClock.at(dataRoot).deliverSource(clockID(recipeID, owner: "watch"), signalledAt: signalledAt)
    }

    public static func list(dataRoot: URL) async throws -> JSONValue {
        let clock = OneClock.at(dataRoot)
        var rows: [JSONValue] = []
        for owner in owners.values.sorted() {
            rows += try await clock.occupied(owner: owner).map { time in
                row(time, payload: Result { try checkedPayload(time) }, listing: true)
            }
        }
        return .object(["status": .string("completed"), "count": .int(Int64(rows.count)), "reads": .array(rows)])
    }

    static func clockID(_ key: String, owner: String) -> String {
        key.hasPrefix(owner + ":") ? key : owner + ":" + key
    }

    public static func cancel(_ id: String, dataRoot: URL) async throws -> JSONValue {
        let wanted = id.trimmingCharacters(in: .whitespacesAndNewlines)
        let clock = OneClock.at(dataRoot)
        var times: [OneClock.Time] = []
        for owner in owners.values.sorted() { times += try await clock.occupied(owner: owner) }
        let named = owners.values.contains { wanted.hasPrefix($0 + ":") }
        var matches = times.filter { $0.id == wanted }
        if matches.isEmpty, !named { matches = times.filter { $0.id == clockID(wanted, owner: $0.owner) } }
        guard !wanted.isEmpty, matches.count == 1, let time = matches.first else {
            throw ToolFailureError("No scheduled read is called \(id).", argumentPath: "$.job_id", accepted: "An id from schedule.list.", effects: .none)
        }
        let made = time.payload?.objectValue?["made"]
        let payload = Result { try checkedPayload(time) }
        if made?.stringValue?.isEmpty != false { _ = try payload.get() }
        guard try await clock.withdraw(time.id, when: {
            $0.isSourceDriven == time.isSourceDriven && $0.payload?.objectValue?["made"] == made
        }) else {
            return .object(["status": .string("unknown"), "reason": .string("The scheduled read changed or another cancellation is settling.")])
        }
        return .object(["status": .string("completed"), "withdrawn": row(time, payload: payload)])
    }

    package static func checkCurrent(_ delivered: OneClock.Time, dataRoot: URL) async throws {
        guard try await OneClock.at(dataRoot).occupied(owner: delivered.owner)
            .contains(where: { $0.id == delivered.id && $0.declarationStamp == delivered.declarationStamp }) else { throw CancellationError() }
    }

    public static func remember(seen: [String], read delivered: OneClock.Time, dataRoot: URL) async throws {
        _ = try await OneClock.at(dataRoot).revise(delivered.id) { try rememberedPayload(seen, on: $0, read: delivered) }
    }

    package static func remember(seen: [String], read delivered: OneClock.Time, sourceDeadline: Date?, dataRoot: URL) async throws {
        try await OneClock.at(dataRoot).revise(delivered, sourceDeadline: sourceDeadline) { try rememberedPayload(seen, on: $0, read: delivered) }
    }

    private static func rememberedPayload(_ seen: [String], on time: OneClock.Time, read delivered: OneClock.Time) throws -> JSONValue? {
        guard owners.values.contains(time.owner), time.owner == delivered.owner,
              time.payload?.objectValue?["made"] == delivered.payload?.objectValue?["made"] else { return nil }
        var payload = try checkedPayload(time)
        guard payload["seen"] != .array(seen.map(JSONValue.string)) else { return nil }
        payload["seen"] = .array(seen.map(JSONValue.string))
        return .object(payload)
    }

    package static func setSourceDeadline(_ deadline: Date?, read: OneClock.Time, ifUnchanged: Bool = false, dataRoot: URL) async throws {
        try await OneClock.at(dataRoot).setSourceDeadline(deadline, for: read, ifUnchanged: ifUnchanged)
    }

    private static func admitsSource(_ id: String, payload: [String: JSONValue]) -> Bool {
        guard let action = changeActions[id], payload["actionId"] == .string(action) else { return false }
        if action == calendarAction, let input = payload["input"]?.objectValue {
            return ["day", "range", "days"].allSatisfy { input[$0] == nil }
        }
        return true
    }

    static func timing(_ input: [String: JSONValue], now: Date, zone: TimeZone, admitsSource: Bool)
        throws -> (rhythm: JSONValue?, next: Date, sourceDriven: Bool) {
        func next(_ fields: [String: JSONValue]) throws -> Date { try SchedulerJobNormalizer.checkedNextOccurrence(fields, after: now, zone: zone) }
        let supplied = ["in_minutes", "interval_seconds", "schedule"].filter { input[$0] != nil && input[$0] != .null }
        guard supplied.count == 1 else { throw TriggerSchedulerError.schedulerInvalid("Supply exactly one of schedule, in_minutes or interval_seconds") }
        if let minutes = input["in_minutes"], minutes != .null {
            return (nil, try next(try SchedulerJobNormalizer.onceInMinutes(minutes, now: { now })), false)
        }
        if let seconds = input["interval_seconds"], seconds != .null {
            guard case .int(let count) = seconds, count >= 60 else {
                throw TriggerSchedulerError.schedulerInvalid("interval_seconds must be an integer of at least 60", path: "$.interval_seconds")
            }
            let fields: [String: JSONValue] = ["type": .string("every"), "seconds": .int(count)]
            return (.object(fields), try next(fields), false)
        }
        switch input["schedule"] {
        case .object(let fields)?:
            let type = try SchedulerJobNormalizer.admittedKind(fields, field: "schedule")
            if type == onChange {
                guard admitsSource, fields.count == 1 else {
                    throw TriggerSchedulerError.schedulerInvalid(
                        "on_change is for local_reminders_watch with reminders.query or local_calendar_watch with an hours_ahead calendar.upcoming read",
                        path: "$.schedule")
                }
                return (nil, now, true)
            }
            if type == "once" { return (nil, try next(fields), false) }
            guard let rhythm = SchedulerJobNormalizer.rhythm(.object(fields), zone: zone), case .object(let checked) = rhythm else {
                _ = try next(fields)
                throw TriggerSchedulerError.schedulerInvalid("schedule.type must name once, every, hourly, daily, weekly, monthly or cron", path: "$.schedule")
            }
            return (rhythm, try next(checked), false)
        case .string(let text)?:
            if let rhythm = SchedulerJobNormalizer.rhythm(.string(text), zone: zone), case .object(let checked) = rhythm {
                return (rhythm, try next(checked), false)
            }
            return (nil, try next(["type": .string("once"), "at": .string(text)]), false)
        default:
            throw TriggerSchedulerError.schedulerInvalid("schedule must be an object or a time string", path: "$.schedule")
        }
    }

    public static func checkedPayload(_ time: OneClock.Time) throws -> [String: JSONValue] {
        guard let kind = owners.first(where: { $0.value == time.owner })?.key,
              case .object(let payload)? = time.payload,
              case .string? = payload["name"] else {
            throw TriggerSchedulerError.persistenceFailure("Scheduled read \(time.id) has no valid saved payload and name." + redeclare)
        }
        if time.isSourceDriven, !admitsSource(time.id, payload: payload)
            || time.rhythm != nil || payload["made"]?.stringValue?.isEmpty != false {
            throw TriggerSchedulerError.persistenceFailure("Scheduled read \(time.id) has an invalid change-driven binding." + redeclare)
        }
        if let seen = payload["seen"] {
            guard case .array(let keys) = seen,
                  keys.allSatisfy({ if case .string = $0 { return true }; return false }) else {
                throw TriggerSchedulerError.persistenceFailure("Scheduled read \(time.id) has invalid saved seen keys." + redeclare)
            }
        }
        if let made = payload["made"] {
            guard case .string = made else {
                throw TriggerSchedulerError.persistenceFailure("Scheduled read \(time.id) has an invalid saved made mark." + redeclare)
            }
        }
        var arguments = payload
        arguments["name"] = nil
        arguments["seen"] = nil
        arguments["made"] = nil
        try SchedulerJobNormalizer.validatePayload(kind: kind, payload: arguments)
        if time.owner == "watch", arguments["input"]?.objectValue == nil {
            throw TriggerSchedulerError.persistenceFailure("Watch \(time.id) has no saved input object." + redeclare)
        }
        return payload
    }

    private static func row(_ time: OneClock.Time, payload: Result<[String: JSONValue], Error>, listing: Bool = false) -> JSONValue {
        let next = listing && !time.isPending ? nil : time.deliveryDate
        var row: [String: JSONValue] = ["id": .string(time.id), "kind": .string(time.owner == "scan" ? "proactive_scan" : "connector_action"),
            "rhythm": time.rhythm ?? .null, "next": next.map { .string(NativeTimestampFormat.fractionalUTCOffset($0)) } ?? .null]
        if listing, let oldest = time.owed?.min() {
            row["oldest_owed"] = .object(["at": .string(NativeTimestampFormat.fractionalUTCOffset(oldest)),
                                        "status": .string("awaiting_owner_result")])
        }
        var fields: [String: JSONValue]
        switch payload {
        case .failure(let error):
            row["status"] = .string("unavailable")
            row["reason"] = .string(error.localizedDescription)
            return .object(row)
        case .success(let saved):
            fields = saved
        }
        fields["seen"] = nil
        fields["made"] = nil
        row["name"] = fields.removeValue(forKey: "name")
        row["payload"] = .object(fields)
        if time.isSourceDriven { row["delivery"] = .string(onChange) }
        if listing, time.owner == "watch" {
            if let fire = time.lastSourceFire {
                let fields = fire.objectValue
                let at = NativeTimestampFormat.parseOptionalISO8601FractionalFirst(fields?["at"]?.stringValue)
                let wake = fields?["wake"]?.stringValue
                row["last_fire"] = if at != nil, wake == "change" || wake == "clock" { fire }
                    else { .object(["status": .string("unknown"), "reason": .string("The saved watch fire is unreadable.")]) }
            } else if let delivered = time.delivered {
                row["last_fire"] = OneClock.fireEvidence(at: delivered, wake: "clock")
            } else {
                row["last_fire"] = .object(["status": .string("unknown"), "reason": .string("This watch has no saved fire.")])
            }
        }
        if time.isSourceDriven, listing {
            let timing = if time.sourceDeadline == nil {
                "Fires on change."
            } else if fields["actionId"] == .string(calendarAction) {
                "Fires on change. The next time is a backstop re-read when the next event enters the calendar window."
            } else {
                "Fires on change. The next time is a backstop re-read."
            }
            row["timing"] = .string(timing)
        }
        return .object(row)
    }
}
