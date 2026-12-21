import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `AgentReadArgs.swift` | Declared arguments for `AgentReadArgs` |

struct AgentReadArgs: DoorArgs {
    static let rootSchemaConstraints: [String: JSONValue] = ["additionalProperties": .bool(false)]
    static let agentField = DoorFieldDescriptor.string("agent", """
        A unique saved participant name or handle, bot:<UUID>, or peer:<UUID> from agent.contacts. Ambiguous names need an exact reference; \
        never guess.
        """).nullable()
    static let jobField = DoorFieldDescriptor.string("job", "A job's id from agent.job: reads that job, its state, check, deliverables and diff. Omit for conversations.").nullable()
    static let awaitJobsField = DoorFieldDescriptor.strings("await_jobs", """
        Ids of your own lines (agent.job, agent self) that this conversation started: the read returns the moment one of them ends, or at \
        once if one already has, with each ended line's answer and its evidence (an answer too large for the read is named with its \
        read_with, which reads it whole) and the rest named. Alone but for wait_seconds, which returns after that long with the lines still \
        working named: no job, agent or filters. Nothing sleeps; Stop lets go of the wait and \
        leaves the lines running.
        """, minItems: 1).nullable()
    static let waitSecondsField = DoorFieldDescriptor.int("wait_seconds", """
        Wait 1–300 seconds on a named conversation, one exchange, its retained exact reply IDs, or the lines await_jobs names. Omit history and listing filters. Untracked IDs are \
        read once without waiting; nothing is resent.
        """, minimum: 1, maximum: 300).nullable()
    static let historyBeforeField = DoorFieldDescriptor.string("history_before", """
        Conversation scrollback only: earlier_before returned by session_history. Omit for recent messages; never sends or restarts a \
        turn.
        """).nullable()
    static let historyExchangeField = DoorFieldDescriptor.string("history_exchange", """
        Conversation scrollback only: read one saved message. Follow next_call for the rest of a long message. Mutually exclusive with history_before and \
        advanced protocol IDs.
        """).nullable()
    static let messageIDField = DoorFieldDescriptor.string("message_id", """
        Advanced exact message/request or bot shelf-entry identity. Normally omit; the app retains it. A reply is not independent proof \
        that work finished.
        """).nullable()
    static let exchangeField = DoorFieldDescriptor.string("exchange", """
        One send's exchange id (message_facts.read_with, a conversation's awaiting list or a held answer's return): reads that send and its \
        answer for its whole life, however old.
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
    static let limitField = DoorFieldDescriptor.int("limit", "Local listing size: coding agents 1–12, bots and Dot 1–100. On a contact's conversation, how many recent messages to return (default 8).", minimum: 1, maximum: 100).nullable()
    static let offsetField = DoorFieldDescriptor.int("offset", """
        With history_exchange, the UTF-8 byte offset from next_call. Otherwise a coding listing offset or NativeAgent reply character offset. For Dot, messages from newest; returned messages are \
        chronological. NativeAgent returns bounded pages; follow the exact next object for Dot or next_offset for other reply pages. \
        Bots use their existing shelf cursor instead.
        """, minimum: 0).nullable()
    static let maxCharsField = DoorFieldDescriptor.int("max_chars", """
        NativeAgent or Dot reply text window in characters; default 8000, more than 16000 reads 16000. Dot retains every omitted \
        character through next.
        """, minimum: 1).nullable()
    static let textOffsetField = DoorFieldDescriptor.int("text_offset", """
        Dot only: character offset within the first selected message, supplied by next. Omit for a fresh read.
        """, minimum: 0).nullable()
    static let sourceVersionField = DoorFieldDescriptor.string("source_version", """
        Dot only: exact retained transcript version from next. Changed source requires a fresh read; omit for a fresh window.
        """).nullable()
    static let doorFields = [
        agentField, AgentMessageArgs.conversationField, jobField, awaitJobsField, AgentContactsArgs.detailsField, waitSecondsField, historyBeforeField,
        historyExchangeField, exchangeField, messageIDField, conversationIDField, taskIDField, pageSizeField, pageTokenField,
        contextIDField, statusField, historyLengthField, includeArtifactsField, statusTimestampAfterField,
        limitField, offsetField, maxCharsField, textOffsetField, sourceVersionField,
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
            throw AgentCommunicationError.invalid("\(given) only filters the task list of an A2A contact: send it in an agent.read of its own, "
                + "with no \(taskIDField.name) or \(exchangeField.name). To page one conversation's history, use \(limitField.name) with "
                + "\(historyBeforeField.name).")
        }
    }
    let agent: String?
    let conversation: String?
    let job: String?
    let awaitJobs: [String]?
    let details: Bool?
    let waitSeconds: Int?
    let historyBefore: String?
    let historyExchange: String?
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
    let textOffset: DoorNumberLiteral?
    let sourceVersion: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        agent = try door.string(Self.agentField)
        conversation = try door.string(AgentMessageArgs.conversationField)
        job = try door.string(Self.jobField)
        awaitJobs = try door.strings(Self.awaitJobsField)
        details = try door.bool(AgentContactsArgs.detailsField)
        waitSeconds = try door.int(Self.waitSecondsField)
        historyBefore = try door.string(Self.historyBeforeField)
        historyExchange = try door.string(Self.historyExchangeField)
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
        textOffset = try door.numberLiteral(Self.textOffsetField)
        sourceVersion = try door.string(Self.sourceVersionField)
    }

    var wire: [String: JSONValue] {
        var fields: [String: JSONValue] = [:]
        fields[Self.agentField.name] = agent.map(JSONValue.string)
        fields[AgentMessageArgs.conversationField.name] = conversation.map(JSONValue.string)
        fields[Self.jobField.name] = job.map(JSONValue.string)
        fields[Self.awaitJobsField.name] = awaitJobs.map { .array($0.map(JSONValue.string)) }
        fields[AgentContactsArgs.detailsField.name] = details.map(JSONValue.bool)
        fields[Self.waitSecondsField.name] = waitSeconds.map { .int(Int64($0)) }
        fields[Self.historyBeforeField.name] = historyBefore.map(JSONValue.string)
        fields[Self.historyExchangeField.name] = historyExchange.map(JSONValue.string)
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
        fields[Self.textOffsetField.name] = textOffset?.wire
        fields[Self.sourceVersionField.name] = sourceVersion.map(JSONValue.string)
        return fields
    }
}
