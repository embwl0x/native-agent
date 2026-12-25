import PersistenceCore
// Blueprint: | `AgentCancelArgs.swift` | Declared arguments for `AgentCancelArgs` |

struct AgentCancelArgs: DoorArgs {
    static let ways: [DoorActionArguments.Way] = [
        .init("one attempt, queue stays", ["job"], without: ["exchange", "conversation", "message_id", "conversation_id", "task_id", "clear_queue"],
              sample: ["attempt": .string("<observed attempt>")]),
        .init("withdraw one waiting send, queue stays", ["exchange"], without: ["job", "attempt", "message_id", "conversation_id", "task_id", "clear_queue"],
              sample: ["agent": .string("<agent>")]),
        .init("current reply in conversation, queue proceeds unless clear_queue:true", ["agent"], without: ["job", "exchange", "attempt"],
              sample: ["conversation": .string("<conversation>"), "clear_queue": .bool(false)])
    ]

    static func reading(_ args: [String: JSONValue], codex: Bool = false) -> JSONValue {
        var target = args.filter { $0.value != .null && ($0.value.stringValue == nil || $0.value.nonblankString != nil) }
        if codex {
            target = target.filter { ["thread", "client_id", "agent"].contains($0.key) }
            if target["thread"] == nil { target["client_id"] = nil }
            return .object(["action": .string(target["thread"] == nil ? "codex.sessions" : "codex.read"), "args": .object(target)])
        }
        if let job = target["job"] { target = ["job": job] }
        else {
            target = target.filter { ["exchange", "agent", "conversation", "conversation_id", "message_id", "task_id"].contains($0.key) }
            if target["agent"] == nil && target["exchange"] == nil && target["conversation_id"] == nil {
                return .object(["action": .string(args["attempt"] == nil ? "agent.contacts" : "agent.jobs"), "args": .object([:])])
            }
        }
        return .object(["action": .string("agent.read"), "args": .object(target)])
    }

    static let rootSchemaConstraints: [String: JSONValue] = ["additionalProperties": .bool(false)]
    static let jobField = DoorFieldDescriptor("job", ThingArgument.nullable(ThingArgument.schema(JobEntry.self,
        "A job from agent.job: stops the attempt running now. A job that already ended is only read. Omit for conversations.")), required: false)
    static let attemptField = DoorFieldDescriptor.string("attempt", """
        With job, the attempt you saw, as stop_with gives it: if the job has moved on, nothing is stopped and its current reading comes back.
        """).nullable()
    static let clearQueueField = DoorFieldDescriptor.bool("clear_queue").nullable()
    static let conversationIDField = DoorFieldDescriptor.string("conversation_id", "Advanced exact conversation identity of the send to stop. Normally omit; the app retains it.").nullable()
    static let messageIDField = DoorFieldDescriptor.string("message_id", "Advanced exact message identity of the send to stop. Normally omit; the app retains it.").nullable()
    static let taskIDField = DoorFieldDescriptor.string("task_id", "Advanced A2A task identity to cancel. Normally omit; the app retains it.").nullable()
    static let exchangeField = DoorFieldDescriptor.string("exchange", """
        One waiting message's exchange id (a conversation's awaiting list or an exact read). One waiting on the user's card is taken back unsent; \
        a held one stops waiting for its answer, however old. Nothing else stops, and an answer that still comes arrives as a message of its own.
        """).nullable()
    static let doorFields = [
        AgentReadArgs.agentField, AgentMessageArgs.conversationField, jobField, attemptField, clearQueueField, conversationIDField, messageIDField,
        taskIDField, exchangeField,
    ]
    let agent: String?
    let conversation: String?
    let job: String?
    let attempt: String?
    let clearQueue: Bool?
    let conversationID: String?
    let messageID: String?
    let taskID: String?
    let exchange: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        agent = try door.thingID(AgentReadArgs.agentField)
        conversation = try door.string(AgentMessageArgs.conversationField)
        job = try door.thingID(Self.jobField)
        attempt = try door.string(Self.attemptField).flatMap { $0.isEmpty ? nil : $0 }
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
        fields[Self.attemptField.name] = attempt.map(JSONValue.string)
        fields[Self.clearQueueField.name] = clearQueue.map(JSONValue.bool)
        fields[Self.conversationIDField.name] = conversationID.map(JSONValue.string)
        fields[Self.messageIDField.name] = messageID.map(JSONValue.string)
        fields[Self.taskIDField.name] = taskID.map(JSONValue.string)
        fields[Self.exchangeField.name] = exchange.map(JSONValue.string)
        return fields
    }
}
