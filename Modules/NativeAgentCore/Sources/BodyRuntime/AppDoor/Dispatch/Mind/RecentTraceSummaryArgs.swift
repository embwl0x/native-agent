import PersistenceCore
import MindCore
import ProviderRouting
import NativeAgentShared
import MacNerves
import SenseCore
// Blueprint: | `RecentTraceSummaryArgs.swift` | Trace selectors for events, receipts, scoped calls and usage |

struct RecentTraceSummaryArgs: DoorArgs {
    static let limitField = DoorFieldDescriptor.int("limit", "Maximum events per page, default 10, capped at 50; with view calls, default 1, at most 20.")
    static let offsetField = DoorFieldDescriptor.int("offset", "Continuation event offset; copy from next_call.")
    static let beforeField = DoorFieldDescriptor.string("before", """
        Inclusive cutoff for events, receipts or calls. Use ISO-8601 or epoch seconds. Copy from next_call when paging.
        """)
    static let viewField = DoorFieldDescriptor.choice("view", ["receipts", "usage", "model_calls", "calls"], """
        Omit for events in traces[] with kind, title, status and payload_keys. Use kind:"tool.dispatch" for dispatch events. \
        receipts or effects_only:true gives traces[].line per finished dispatch, non-reads first. calls requires one action \
        and returns calls[] with action, args and at. usage sums recorded model calls across conversations, defaults since \
        to today and reports missing measurements and retention coverage.
        """)
    static let actionField = DoorFieldDescriptor.string("action", "Required for calls. Selects one action by its exact name. For events and receipts this is equivalent to name.")
    static let byField = DoorFieldDescriptor.choice("by", ["model", "surface", "day", "turn"], """
        Usage grouping; default model. day uses local calendar dates. turn sums each turn's calls, newest first, up to limit; \
        turn_id narrows usage to one turn.
        """)
    static let effectsOnlyField = DoorFieldDescriptor.bool("effects_only", """
        Successful non-read receipts, excluding previews and explicit no-effect results. Use fields to read recorded evidence. \
        Check the affected state to establish whether an effect persists.
        """)
    static let sinceField = DoorFieldDescriptor.string("since", """
        A local date word or an ISO-8601 timestamp with Z or an offset. Reads the complete retained time window without \
        tail scan limits; response pagination still applies.
        """, format: "date-time")
    static let completedTurnsField = DoorFieldDescriptor.int("completed_turns", """
        Last N finished turns, capped at 50. Includes completed, failed and cancelled turns.
        """)
    static let kindField = DoorFieldDescriptor.string("kind", "Optional event kind substring, e.g. tool.dispatch or turn.terminal; action names belong in name.")
    static let nameField = DoorFieldDescriptor.string("name", """
        Optional exact action filter, e.g. mac.clipboard_read. For returned values add fields:[name,args,result,receipt].
        """)
    static let statusField = DoorFieldDescriptor.string("status", "Optional exact status filter.")
    static let scopeField = DoorFieldDescriptor.choice("scope", ["conversation", "all"], """
        Event reads with omitted scope or conversation require a verified calling conversation or a nonblank session_id. Calls, receipts and \
        usage span all by default. all reads every conversation and the agent's background life (rows with session_id null). Takes no session_id.
        """)
    static let sessionIDField = DoorFieldDescriptor.string("session_id", """
        Exact conversation id for events, receipts or calls. For every conversation and the background life, use scope:all.
        """)
    static let turnIDField = DoorFieldDescriptor.string("turn_id", "Optional exact turn id filter.")
    static let receiptIDField = DoorFieldDescriptor.string("receipt_id", """
        Exact dispatch receipt id, including from an expired result handle or a life row; found in any conversation; reads \
        retained evidence without repeating the operation.
        """)
    static let fieldsField = DoorFieldDescriptor.strings("fields", """
        Request traces[].payload keys on events or receipts. Only retained keys that fit are included. Up to 16 keys of \
        80 characters each share 8 KiB per page. A row may have no payload.
        """, minItems: 1, maxItems: 16, maxItemLength: 80)
    static let doorFields = [
        limitField, offsetField, beforeField, viewField, byField, effectsOnlyField, sinceField,
        completedTurnsField, kindField, nameField, statusField, scopeField, sessionIDField, turnIDField,
        receiptIDField, fieldsField, actionField,
    ]
    let limit: DoorNumberLiteral?
    let offset: DoorNumberLiteral?
    let before: String?
    let view: String?
    let by: String?
    let effectsOnly: Bool?
    let since: String?
    let completedTurns: DoorNumberLiteral?
    let kind: String?
    let name: String?
    let status: String?
    let scope: String?
    let sessionID: String?
    let turnID: String?
    let receiptID: String?
    let fields: [String]?
    let action: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        limit = try door.numberLiteral(Self.limitField)
        offset = try door.numberLiteral(Self.offsetField)
        before = try door.string(Self.beforeField)
        view = try door.string(Self.viewField)
        by = try door.string(Self.byField)
        effectsOnly = try door.bool(Self.effectsOnlyField)
        since = try door.string(Self.sinceField)
        completedTurns = try door.numberLiteral(Self.completedTurnsField)
        kind = try door.string(Self.kindField)
        name = try door.string(Self.nameField)
        status = try door.string(Self.statusField)
        scope = try door.string(Self.scopeField)
        sessionID = try door.string(Self.sessionIDField)
        turnID = try door.string(Self.turnIDField)
        receiptID = try door.string(Self.receiptIDField)
        fields = try door.strings(Self.fieldsField)
        action = try door.string(Self.actionField)
    }

    var wire: [String: JSONValue] {
        var fields: [String: JSONValue] = [:]
        fields[Self.limitField.name] = limit?.wire
        fields[Self.offsetField.name] = offset?.wire
        fields[Self.beforeField.name] = before.map(JSONValue.string)
        fields[Self.viewField.name] = view.map(JSONValue.string)
        fields[Self.byField.name] = by.map(JSONValue.string)
        fields[Self.effectsOnlyField.name] = effectsOnly.map(JSONValue.bool)
        fields[Self.sinceField.name] = since.map(JSONValue.string)
        fields[Self.completedTurnsField.name] = completedTurns?.wire
        fields[Self.kindField.name] = kind.map(JSONValue.string)
        fields[Self.nameField.name] = name.map(JSONValue.string)
        fields[Self.statusField.name] = status.map(JSONValue.string)
        fields[Self.scopeField.name] = scope.map(JSONValue.string)
        fields[Self.sessionIDField.name] = sessionID.map(JSONValue.string)
        fields[Self.turnIDField.name] = turnID.map(JSONValue.string)
        fields[Self.receiptIDField.name] = receiptID.map(JSONValue.string)
        fields[Self.fieldsField.name] = self.fields.map { .array($0.map(JSONValue.string)) }
        fields[Self.actionField.name] = action.map(JSONValue.string)
        return fields
    }
}
