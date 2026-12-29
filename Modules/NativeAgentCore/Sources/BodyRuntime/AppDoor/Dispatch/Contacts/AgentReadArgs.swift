import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `AgentReadArgs.swift` | Declared arguments for `AgentReadArgs` |

struct AgentReadArgs: DoorArgs {
    static let rootSchemaConstraints: [String: JSONValue] = ["additionalProperties": .bool(false)]
    static let agentField = DoorFieldDescriptor("agent", ThingArgument.nullable(ThingArgument.schema(AgentContactEntry.self, """
        A unique saved participant name or handle, bot:<UUID>, or peer:<UUID> from agent.contacts. Ambiguous names need an exact reference; \
        never guess.
        """)), required: false)
    static let jobField = DoorFieldDescriptor("job", ThingArgument.nullable(ThingArgument.schema(JobEntry.self,
        "A job from agent.job: reads that job, its state, check, deliverables and diff. Omit for conversations.")), required: false)
    static let attemptField = DoorFieldDescriptor.string("attempt", """
        With job, as look_again_with gives it: reads the same session once more for an attempt whose ending is unknown. Sends nothing.
        """).nullable()
    static let awaitJobsField = DoorFieldDescriptor.things("await_jobs", JobEntry.self, """
        Jobs or sends given out here. Wait until one ends, needs an answer or loses its runner. Optional wait_seconds bounds the wait. \
        Use read_with for a cut answer. The user or Stop releases the wait and leaves jobs running.
        """).nullable()
    static let waitSecondsField = DoorFieldDescriptor.int("wait_seconds", """
        Wait 1–300 seconds on job, await_jobs, a conversation, exchange or exact reply IDs. Filters apply after waiting. \
        Untracked reply IDs read once. Nothing is resent.
        """, minimum: 1).nullable()
    static let cursorField = DoorFieldDescriptor.string("cursor", """
        With job, opens one background result via read_with. In conversation use next_cursor for more or a cut exchange's \
        cursor with limit 1 for all of it. A send opens whole by exchange.
        """).nullable()
    static let sinceField = DoorFieldDescriptor.string("since", """
        In a conversation, only exchanges with something said since: a local day, a length like 3h or an ISO time.
        """, format: "date-time").nullable()
    static let messageIDField = DoorFieldDescriptor.string("message_id", """
        Advanced exact message/request or bot shelf-entry identity. Normally omit; the app retains it. A reply is not independent proof \
        that work finished.
        """).nullable()
    static let exchangeField = DoorFieldDescriptor.string("exchange", """
        Open a saved exchange, message, return or relay by id alone, including a unique short id. Shows what came of it.
        """).nullable()
    static let conversationIDField = DoorFieldDescriptor.string("conversation_id", """
        Advanced exact conversation identity for NativeAgent reply recovery; bots may use bot:<UUID>. Normally omit. Coding receipt \
        reads do not accept a conversation filter.
        """).nullable()
    static let taskIDField = DoorFieldDescriptor.string("task_id", "Advanced A2A task identity to retrieve. Normally omit; the app retains it.").nullable()
    static let pageSizeField = DoorFieldDescriptor.int("page_size", "A2A task listing page size.", minimum: 1, maximum: 100).nullable()
    static let pageTokenField = DoorFieldDescriptor.string("page_token", "A2A nextPageToken from the previous listing.").nullable()
    static let contextIDField = DoorFieldDescriptor.string("context_id", "A2A task listing context filter.").nullable()
    static let statusField = DoorFieldDescriptor.string("status", "A2A task listing status, for example TASK_STATE_WORKING.").nullable()
    static let historyLengthField = DoorFieldDescriptor.int("history_length", "Maximum messages in each listed A2A task's history.", minimum: 0).nullable()
    static let includeArtifactsField = DoorFieldDescriptor.bool("include_artifacts").nullable()
    static let statusTimestampAfterField = DoorFieldDescriptor.string("status_timestamp_after",
        "A2A tasks updated at or after this local date word or RFC3339 timestamp.", format: "date-time").nullable()
    static let limitField = DoorFieldDescriptor.int("limit", """
        How many exchanges, at most 100. Omit to fill the page: the recent ones come whole, older ones in a line each.
        """, minimum: 1).nullable()
    static let offsetField = DoorFieldDescriptor.int("offset", """
        A coding listing offset, or the character offset of an exact NativeAgent reply: follow next_offset.
        """, minimum: 0).nullable()
    static let maxCharsField = DoorFieldDescriptor.int("max_chars", """
        The text window of an exact NativeAgent reply, in characters; default 8000, more than 16000 reads 16000.
        """, minimum: 1).nullable()
    static let doorFields = [
        agentField, AgentMessageArgs.conversationField, jobField, Projects.Destination.field, attemptField, awaitJobsField, AgentContactsArgs.detailsField, waitSecondsField, cursorField, sinceField,
        exchangeField, messageIDField, conversationIDField, taskIDField, pageSizeField, pageTokenField,
        contextIDField, statusField, historyLengthField, includeArtifactsField, statusTimestampAfterField,
        limitField, offsetField, maxCharsField,
    ]
    static let listingFields = [
        pageSizeField.name: "pageSize", pageTokenField.name: "pageToken", contextIDField.name: "contextId", statusField.name: "status",
        historyLengthField.name: "historyLength", includeArtifactsField.name: "includeArtifacts",
        statusTimestampAfterField.name: "statusTimestampAfter",
    ]

    static func hasListingFilters(_ fields: [String: JSONValue]) -> Bool {
        fields.contains { listingFields[$0.key] != nil && $0.value != .null }
    }

    static func validateListing(_ fields: [String: JSONValue], peer: AgentPeerContact?) throws {
        guard hasListingFilters(fields) else { return }
        guard peer?.transport == .a2a, peer?.ability == nil,
              fields[taskIDField.name]?.stringValue == nil,
              fields[exchangeField.name]?.nonblankString == nil else {
            let given = fields.filter { listingFields[$0.key] != nil && $0.value != .null }.keys.sorted().joined(separator: ", ")
            throw AgentCommunicationError.invalid(.filterMisplaced, "\(given) only filters the task list of an A2A contact: send it in an agent.read of its own, "
                + "with no \(taskIDField.name) or \(exchangeField.name). To read on in one conversation, use \(cursorField.name).")
        }
    }
    let agent: String?
    let conversation: String?
    let job: String?
    let destination: JSONValue?
    let attempt: String?
    let awaitJobs: [String]?
    let details: Bool?
    let waitSeconds: Int?
    let cursor: String?
    let since: String?
    let exchange: String?
    let messageID: String?
    let conversationID: String?
    let taskID: String?
    let pageSize: Int?
    let pageToken: String?
    let contextID: String?
    let status: String?
    let historyLength: DoorNumberLiteral?
    let includeArtifacts: Bool?
    let statusTimestampAfter: String?
    let limit: DoorNumberLiteral?
    let offset: DoorNumberLiteral?
    let maxChars: DoorNumberLiteral?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        agent = try door.thingID(Self.agentField)
        conversation = try door.string(AgentMessageArgs.conversationField)
        job = try door.thingID(Self.jobField)
        destination = try door.value(Projects.Destination.field)
        attempt = try door.string(Self.attemptField).flatMap { $0.isEmpty ? nil : $0 }
        awaitJobs = try door.things(Self.awaitJobsField)?.map(\.id)
        details = try door.bool(AgentContactsArgs.detailsField)
        waitSeconds = try door.int(Self.waitSecondsField)
        cursor = try door.string(Self.cursorField)
        since = try door.string(Self.sinceField)
        exchange = try door.string(Self.exchangeField)
        messageID = try door.string(Self.messageIDField)
        conversationID = try door.string(Self.conversationIDField)
        taskID = try door.string(Self.taskIDField)
        pageSize = try door.int(Self.pageSizeField)
        pageToken = try door.string(Self.pageTokenField)
        contextID = try door.string(Self.contextIDField)
        status = try door.string(Self.statusField)
        historyLength = try door.numberLiteral(Self.historyLengthField)
        includeArtifacts = try door.bool(Self.includeArtifactsField)
        statusTimestampAfter = try door.string(Self.statusTimestampAfterField)
        limit = try door.numberLiteral(Self.limitField)
        offset = try door.numberLiteral(Self.offsetField)
        maxChars = try door.numberLiteral(Self.maxCharsField)
    }

    var wire: [String: JSONValue] {
        var fields: [String: JSONValue] = [:]
        fields[Self.agentField.name] = agent.map(JSONValue.string)
        fields[AgentMessageArgs.conversationField.name] = conversation.map(JSONValue.string)
        fields[Self.jobField.name] = job.map(JSONValue.string)
        fields[Projects.Destination.field.name] = destination
        fields[Self.attemptField.name] = attempt.map(JSONValue.string)
        fields[Self.awaitJobsField.name] = awaitJobs.map { .array($0.map(JSONValue.string)) }
        fields[AgentContactsArgs.detailsField.name] = details.map(JSONValue.bool)
        fields[Self.waitSecondsField.name] = waitSeconds.map { .int(Int64($0)) }
        fields[Self.cursorField.name] = cursor.map(JSONValue.string)
        fields[Self.sinceField.name] = since.map(JSONValue.string)
        fields[Self.exchangeField.name] = exchange.map(JSONValue.string)
        fields[Self.messageIDField.name] = messageID.map(JSONValue.string)
        fields[Self.conversationIDField.name] = conversationID.map(JSONValue.string)
        fields[Self.taskIDField.name] = taskID.map(JSONValue.string)
        fields[Self.pageSizeField.name] = pageSize.map { .int(Int64($0)) }
        fields[Self.pageTokenField.name] = pageToken.map(JSONValue.string)
        fields[Self.contextIDField.name] = contextID.map(JSONValue.string)
        fields[Self.statusField.name] = status.map(JSONValue.string)
        fields[Self.historyLengthField.name] = historyLength?.wire
        fields[Self.includeArtifactsField.name] = includeArtifacts.map(JSONValue.bool)
        fields[Self.statusTimestampAfterField.name] = statusTimestampAfter.map(JSONValue.string)
        fields[Self.limitField.name] = limit?.wire
        fields[Self.offsetField.name] = offset?.wire
        fields[Self.maxCharsField.name] = maxChars?.wire
        return fields
    }
}
