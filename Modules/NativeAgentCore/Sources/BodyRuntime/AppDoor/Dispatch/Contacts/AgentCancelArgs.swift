import PersistenceCore
// Blueprint: | `AgentCancelArgs.swift` | Declared arguments for `AgentCancelArgs` |

struct AgentCancelArgs: DoorArgs {
    static let rootSchemaConstraints: [String: JSONValue] = ["additionalProperties": .bool(false)]
    static let jobField = DoorFieldDescriptor.string("job", "A job's id from agent.job: stops active work or releases an unjudged ending. Omit for conversations.").nullable()
    static let clearQueueField = DoorFieldDescriptor.bool("clear_queue").nullable()
    static let conversationIDField = DoorFieldDescriptor.string("conversation_id", "Advanced exact conversation identity of the send to stop. Normally omit; the app retains it.").nullable()
    static let messageIDField = DoorFieldDescriptor.string("message_id", "Advanced exact message identity of the send to stop. Normally omit; the app retains it.").nullable()
    static let taskIDField = DoorFieldDescriptor.string("task_id", "Advanced A2A task identity to cancel. Normally omit; the app retains it.").nullable()
    static let exchangeField = DoorFieldDescriptor.string("exchange", """
        One held message's exchange id (a conversation's awaiting list or an exact read): lets go of waiting for its answer, however old; \
        nothing else stops. An answer that still comes arrives as a message of its own.
        """).nullable()
    static let doorFields = [
        AgentReadArgs.agentField, AgentMessageArgs.conversationField, jobField, clearQueueField, conversationIDField, messageIDField,
        taskIDField, exchangeField,
    ]
    let agent: String?
    let conversation: String?
    let job: String?
    let clearQueue: Bool?
    let conversationID: String?
    let messageID: String?
    let taskID: String?
    let exchange: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        agent = try door.string(AgentReadArgs.agentField)
        conversation = try door.string(AgentMessageArgs.conversationField)
        job = try door.string(Self.jobField)
        clearQueue = try door.bool(Self.clearQueueField)
        conversationID = try door.string(Self.conversationIDField).flatMap { $0.isEmpty ? nil : $0 }
        messageID = try door.string(Self.messageIDField).flatMap { $0.isEmpty ? nil : $0 }
        taskID = try door.string(Self.taskIDField).flatMap { $0.isEmpty ? nil : $0 }
        exchange = try door.string(Self.exchangeField).flatMap { $0.isEmpty ? nil : $0 }
    }

    var wire: [String: JSONValue] {
        var fields: [String: JSONValue] = [:]
        fields[AgentReadArgs.agentField.name] = agent.map(JSONValue.string)
        fields[AgentMessageArgs.conversationField.name] = conversation.map(JSONValue.string)
        fields[Self.jobField.name] = job.map(JSONValue.string)
        fields[Self.clearQueueField.name] = clearQueue.map(JSONValue.bool)
        fields[Self.conversationIDField.name] = conversationID.map(JSONValue.string)
        fields[Self.messageIDField.name] = messageID.map(JSONValue.string)
        fields[Self.taskIDField.name] = taskID.map(JSONValue.string)
        fields[Self.exchangeField.name] = exchange.map(JSONValue.string)
        return fields
    }
}
