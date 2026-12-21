import PersistenceCore
// Blueprint: | `SearchChatHistoryArgs.swift` | Declared arguments for `SearchChatHistoryArgs` |

struct SearchChatHistoryArgs: DoorArgs {
    static let queryField = DoorFieldDescriptor.string("query", """
        Words or phrase to find in messages. A time bound alone gives one digest per conversation. With no query, \
        session_id (with or without a time bound) or a speaker, relay or attribution filter gives messages in time order.
        """)
    static let sessionIDField = DoorFieldDescriptor.string("session_id", """
        Optional conversation id to restrict search to one conversation, e.g. a Mac, iOS, or telegram conversation id.
        """)
    static let currentSessionIDField = DoorFieldDescriptor.string("current_session_id", """
        Current conversation supplied by the runtime for scope resolution and is_current_session labels; distinct from the \
        session_id search filter.
        """)
    static let scopeField = DoorFieldDescriptor.choice("scope", ["all_sessions", "current_session", "previous_session"], """
        One requested scope: all_sessions (default), current_session, or previous_session. An unavailable current or previous \
        conversation returns incomplete coverage. previous_session reopens the \"Since last session\" anchor on this surface, \
        excluding machine/bridge runs; it accepts no query, returning that conversation's tail.
        """)
    static let roleField = DoorFieldDescriptor.string("role", """
        Optional role: user/assistant/tool/system. user includes agents through bridges; owner means only the user on their \
        own door. tool explicitly searches persisted argument/result/status receipts, possibly redacted/truncated; ordinary \
        search excludes them.
        """)
    static let authorField = DoorFieldDescriptor.string("author", """
        Filter by the existing author label, such as owner or an agent's name. User-role hits include author and author_route. \
        Use speaker for recorded authorship.
        """)
    static let modeField = DoorFieldDescriptor.choice("mode", ["hybrid", "exact", "continuity"], """
        hybrid (default), exact substring or continuity. For requested conversation resumption/revisiting, continuity returns \
        up to four hits with bounded neighboring user/assistant messages, preserving decision/correction context. Retrieves \
        nothing until invoked.
        """)
    static let limitField = DoorFieldDescriptor.int("limit", """
        Results per page, default 8; capped at 8 conversations for date-only digests, 4 hits for continuity, otherwise 12 hits.
        """)
    static let offsetField = DoorFieldDescriptor.int("offset", "result offset for a follow-up page; omit on the first search")
    static let beforeField = DoorFieldDescriptor.string("before", """
        Optional exclusive upper bound as a local date word or ISO8601 timestamp. Omitted/null/empty is unbounded. Unknown-timestamp matches are excluded and \
        reported.
        """, format: "date-time")
    static let afterField = DoorFieldDescriptor.string("after", """
        Optional exclusive lower bound as a local date word or ISO8601 timestamp. Omitted/null/empty is unbounded. Unknown-timestamp matches are excluded and \
        reported.
        """, format: "date-time")
    static let sinceField = DoorFieldDescriptor.string("since", """
        Optional lower bound as a local date word, ISO8601 timestamp or a positive relative duration such as 1d, 7d or 2h. Combined with after, the later \
        bound applies.
        """, format: "date-time")
    static let sortField = DoorFieldDescriptor.suggestedString("sort", ["relevance", "oldest", "newest"], """
        Default relevance, or newest when there is no query and a role, author, speaker, relay or attribution filter; oldest/newest sorts matches chronologically regardless of relevance, and their other spellings (latest, \
        recent, desc, earliest, asc) read the same. all_sessions + oldest finds \
        earliest matches. Use mode exact for whole phrases; hybrid may match individual words. Chronology does not prove \
        original authorship.
        """)
    static let doorFields = [
        queryField, sessionIDField, currentSessionIDField, scopeField, roleField, authorField,
        speakerField, relayField, attributionField, modeField,
        limitField, offsetField, beforeField, afterField, sinceField, sortField,
    ]
    let query: String?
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
        sessionID = try door.string(Self.sessionIDField)
        currentSessionID = try door.string(Self.currentSessionIDField)
        scope = try door.string(Self.scopeField)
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
