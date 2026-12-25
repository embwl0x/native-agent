import PersistenceCore
// Blueprint: | `SearchChatHistoryArgs.swift` | Declared arguments for `SearchChatHistoryArgs` |

struct SearchChatHistoryArgs: DoorArgs {
    static let queryField = DoorFieldDescriptor.string("query", "Words or phrase. Omit for newest.")
    static let fullField = DoorFieldDescriptor.bool("full", "Give text on each hit instead of previews or day digests.")
    static let sessionIDField = DoorFieldDescriptor.thing("session_id", ConversationEntry.self, "Search one conversation.")
    static let currentSessionIDField = DoorFieldDescriptor.string("current_session_id", "Supplied by the runtime.")
    static let scopeField = DoorFieldDescriptor.choice("scope", ["all_sessions", "current_session", "previous_session", "all", "current", "previous"],
        "Defaults to all. Previous uses the “Since last session” anchor, excluding machine and bridge runs.")
    static let roleField = DoorFieldDescriptor.string("role", """
        user includes bridges. owner selects only the user’s own messages. Also assistant, system or tool. Only tool searches receipts, which may be redacted or cut.
        """)
    static let authorField = DoorFieldDescriptor.string("author", "Author label such as owner or a name. Use speaker for recorded authorship.")
    static let modeField = DoorFieldDescriptor.choice("mode", ["words", "exact", "continuity", "quotes"],
        "words ranks fragments and plurals. exact needs the phrase. continuity adds neighbors. quotes adds reply blockquotes.")
    static let limitField = DoorFieldDescriptor.int("limit",
        "Default 8, maximum 8 for digests, 4 for continuity, otherwise 50. Scripts get all hits unless limited.")
    static let offsetField = DoorFieldDescriptor.int("offset", "Start after this many results.")
    static let bound = "Exclusive local date word or ISO8601 timestamp. Excludes and counts undated matches."
    static let beforeField = DoorFieldDescriptor.string("before", bound, format: "date-time")
    static let afterField = DoorFieldDescriptor.string("after", bound, format: "date-time")
    static let sinceField = DoorFieldDescriptor.string("since", "Local date word, ISO8601 timestamp or duration like 2h or 7d. Later of since and after wins.", format: "date-time")
    static let sortField = DoorFieldDescriptor.suggestedString("sort", ["relevance", "oldest", "newest"],
        "Relevance with words, newest without. Also latest, recent, desc, earliest or asc. Order cannot prove authorship.")
    static let doorFields = [
        queryField, fullField, sessionIDField, currentSessionIDField, scopeField, roleField, authorField,
        speakerField, relayField, attributionField, modeField,
        limitField, offsetField, beforeField, afterField, sinceField, sortField,
    ]
    let query: String?
    let full: Bool
    let sessionID: String?
    let currentSessionID: String?
    let scope: String?
    let role: String?
    let author: String?
    let attributionFilter: AttributionFilter?
    let mode: String?
    let limit: DoorNumberLiteral?
    let offset: DoorNumberLiteral?
    let before: String?
    let after: String?
    let since: String?
    let sort: String?

    init(workQuery: String, sessionID: String?, limit: Int, offset: Int) {
        query = workQuery
        full = false
        self.sessionID = sessionID
        currentSessionID = nil
        scope = "all_sessions"
        role = nil
        author = nil
        attributionFilter = nil
        mode = "continuity"
        self.limit = .int(Int64(limit))
        self.offset = .int(Int64(offset))
        before = nil
        after = nil
        since = nil
        sort = "newest"
    }

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        query = try door.string(Self.queryField)
        full = try door.bool(Self.fullField) ?? false
        sessionID = try door.thingID(Self.sessionIDField)
        currentSessionID = try door.string(Self.currentSessionIDField)
        scope = switch try door.string(Self.scopeField) {
        case "all": "all_sessions"
        case "current": "current_session"
        case "previous": "previous_session"
        case let value: value
        }
        role = try door.string(Self.roleField)
        author = try door.string(Self.authorField)
        attributionFilter = try AttributionFilter(door: &door)
        mode = try door.string(Self.modeField)
        limit = try door.numberLiteral(Self.limitField)
        offset = try door.numberLiteral(Self.offsetField)
        before = try door.string(Self.beforeField)
        after = try door.string(Self.afterField)
        since = try door.string(Self.sinceField)
        sort = try door.string(Self.sortField)
    }

    var wire: [String: JSONValue] {
        var fields = attributionFilter?.wire ?? [:]
        if full { fields[Self.fullField.name] = .bool(true) }
        fields[Self.queryField.name] = query.map(JSONValue.string)
        fields[Self.sessionIDField.name] = sessionID.map(JSONValue.string)
        fields[Self.currentSessionIDField.name] = currentSessionID.map(JSONValue.string)
        fields[Self.scopeField.name] = scope.map(JSONValue.string)
        fields[Self.roleField.name] = role.map(JSONValue.string)
        fields[Self.authorField.name] = author.map(JSONValue.string)
        fields[Self.modeField.name] = mode.map(JSONValue.string)
        fields[Self.limitField.name] = limit?.wire
        fields[Self.offsetField.name] = offset?.wire
        fields[Self.beforeField.name] = before.map(JSONValue.string)
        fields[Self.afterField.name] = after.map(JSONValue.string)
        fields[Self.sinceField.name] = since.map(JSONValue.string)
        fields[Self.sortField.name] = sort.map(JSONValue.string)
        return fields
    }
}
