import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `TraceFilters.swift` | What narrows a read of what the agent did: the fields events, receipts, kept calls and usage share, each action taking its own few, and how a time, a blank filter and a scope are read |

struct TraceFilters: Sendable {
    static let limitField = DoorFieldDescriptor.int("limit", "Rows to give: a model's page is 10 unless asked, at most 50; a script gets every match, or as many as limit says.")
    static let offsetField = DoorFieldDescriptor.int("offset", "Copy from next_call.")
    static let beforeField = DoorFieldDescriptor.string("before", "Through a local day, ISO time or epoch seconds. Copy from next_call.")
    static let sinceField = DoorFieldDescriptor.string("since", "From a local day, a length like 3h or an ISO time with zone, across the retained window.", format: "date-time")
    static let completedTurnsField = DoorFieldDescriptor.int("completed_turns", "Last N completed, failed or cancelled turns. Up to 50 for a model.")
    static let kindField = DoorFieldDescriptor.string("kind", "Event kind substring, e.g. tool.dispatch or turn.terminal.")
    static let nameField = DoorFieldDescriptor.string("name", "One exact action, e.g. mac.clipboard_read.")
    static let statusField = DoorFieldDescriptor.string("status", "Exact status as a row says it, e.g. failed, refused or cancelled.")
    static let effectsOnlyField = DoorFieldDescriptor.bool("effects_only",
        "Successful non-reads without previews or explicit no-effect results. Check the state to verify an effect persists.")
    static let scopeField = DoorFieldDescriptor.choice("scope", ["conversation", "all"], "Calling conversation or all, including background activity.")
    static let sessionIDField = DoorFieldDescriptor.string("session_id", "One conversation, by its exact id.")
    static let turnIDField = DoorFieldDescriptor.string("turn_id", "One turn, by its exact id.")
    static let eventReceiptField = DoorFieldDescriptor.thing("receipt_id", TraceReceipt.self, "One exact dispatch receipt.")
    static let receiptIDField = DoorFieldDescriptor("receipt_id",
        ThingArgument.oneOrMany(TraceReceipt.self, "Receipt or list by exact id, including ids from expired handles."), required: false)
    static let fieldsField = DoorFieldDescriptor.strings("fields",
        "Only these payload keys, e.g. args, result, receipt. Up to 16 of 80 characters each, sharing 8 KiB on a model page.",
        minItems: 1, maxItems: 16, maxItemLength: 80)

    let wire: [String: JSONValue]
    let receiptIDs: [String]?
    var limit: Int? { wire["limit"]?.exactIntegerValue }
    var before: String? { wire["before"]?.stringValue }

    init(door: inout DoorObjectDecoder, _ declared: [DoorFieldDescriptor]) throws(DoorDecodeError) {
        var values: [String: JSONValue] = [:]
        for field in declared { values[field.name] = try door.value(field) }
        if let raw = values["receipt_id"] {
            let ids = (raw.arrayValue ?? [raw]).compactMap { ThingArgument.id($0)?.trimmedNonEmpty }
            guard !ids.isEmpty, ids.count == (raw.arrayValue?.count ?? 1) else {
                throw DoorDecodeError(path: door.path + ".receipt_id", accepted: "one or more nonblank receipt ids")
            }
            var seen = Set<String>()
            let unique = ids.filter { seen.insert($0).inserted }
            receiptIDs = unique
            values["receipt_id"] = unique.count == 1 ? .string(unique[0]) : .array(unique.map(JSONValue.string))
        } else { receiptIDs = nil }
        wire = values
    }

    func text(_ key: String) throws -> String? {
        guard let raw = wire[key]?.stringValue else { return nil }
        guard let value = raw.trimmedNonEmpty else {
            throw ToolFailureError("\(key) must be nonblank. Nothing was read.", argumentPath: key, effects: .none,
                                   code: "blank_filter", recovery: .correctArguments)
        }
        return value
    }

    static func time(_ text: String, end: Bool) -> Date? {
        if let instant = NativeTimestampFormat.parseISO8601FractionalFirst(text) { return instant }
        let day = NativeTimestampFormat.dateWordWindow(text)
            ?? NativeTimestampFormat.parseCalendarDay(text).flatMap { Calendar.current.dateInterval(of: .day, for: $0) }
        return day.map { end ? Date(timeIntervalSinceReferenceDate: $0.end.timeIntervalSinceReferenceDate.nextDown) : $0.start }
    }

    func cutoff(_ now: Date) throws -> Date? {
        guard let before else { return nil }
        guard let date = Double(before).map(Date.init(timeIntervalSince1970:)) ?? Self.time(before, end: true),
              date.timeIntervalSince1970.isFinite else {
            throw ToolFailureError("before takes a local day, ISO time or epoch seconds.", argumentPath: "before", effects: .none)
        }
        return min(date, now)
    }

    func start() throws -> Date? {
        guard let since = wire["since"]?.stringValue else { return nil }
        return try Self.start(since)
    }

    static func start(_ since: String) throws -> Date {
        guard let date = time(since, end: false) else {
            throw ToolFailureError("since takes a local day, a length like 3h or an ISO time with a timezone.", argumentPath: "since", effects: .none)
        }
        return date
    }

    func session(turn: Turn, ownWhenOmitted: Bool) throws -> String? {
        let named = try text("session_id"), scope = wire["scope"]?.stringValue
        switch scope {
        case _ where named != nil && (scope == nil || scope == "conversation" || scope == "all"): return named
        case "conversation"?:
            guard let verified = turn.verifiedSessionID.trimmedNonEmpty else {
                throw ToolFailureError("scope:conversation reads the calling conversation, and this call has none. Leave scope out to read everything. "
                    + "Nothing was read.", argumentPath: "scope", effects: .none)
            }
            return verified
        case nil: return ownWhenOmitted ? turn.verifiedSessionID.trimmedNonEmpty : nil
        case "all"?: return nil
        default: throw ToolFailureError("scope is conversation or all. Nothing was read.", argumentPath: "scope", effects: .none)
        }
    }

    static func requireGlobalRead(_ action: String, turn: Turn) throws {
        guard !turn.untrustedSteering else {
            throw AutonomyGateError.toolDenied(reason: "I can’t use \(action) beyond this conversation while an untrusted agent steers this turn.")
        }
    }
}
