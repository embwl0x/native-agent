import Foundation
import PersistenceCore
// Blueprint: | `AgentMessageArgs.swift` | Declared arguments for `AgentMessageArgs` |

struct AgentMessageArgs: DoorArgs {
    static let rootSchemaConstraints: [String: JSONValue] = ["additionalProperties": .bool(false)]
    static let argumentNames = ["agent": ["to"]]
    static let agentField = DoorFieldDescriptor.thing("agent", AgentContactEntry.self, """
        A unique saved participant name or handle, bot:<UUID>, or peer:<UUID> from agent.contacts. Ambiguous names need an exact reference; \
        never guess.
        """, required: true, subject: true)
    static let textField = DoorFieldDescriptor.string("text", "The message to send.", required: true)
    static let filesField = DoorFieldDescriptor.objects("files", AgentMessageFiles.Attachment.self, description: """
            Optional file attachments in the reply attachment's local-path form: [{path}]. A2A only; other adapters refuse before \
            sending text. At most four regular files, 8 MiB total, behind the ordinary attachment and secret fences. Queued paths are \
            read when the send executes; missing, empty, unreadable or secret-bearing files refuse the whole send.
            """, maxItems: 4).nullable()
    static let conversationField = DoorFieldDescriptor.string("conversation", """
        Optional human conversation label, such as browser work, for adapters supporting separate conversations. Omit to use this participant's \
        current conversation. Home message shortcuts also take args {text, conversation}. Bots have one continuous conversation: omit this \
        field for bots. Opening a bot by name shows its latest full saved reply. On supported routes, an unused label starts a separate \
        conversation; on a read it selects an existing one. The app retains the underlying identities.
        """).nullable()
    static let newConversationField = DoorFieldDescriptor.bool("new_conversation").nullable()
    static let expectsReplyField = DoorFieldDescriptor.bool("expects_reply", """
        false for a message needing no answer; it never waits for one. Acceptance is still owed until the recipient receives it. Omit for questions \
        and work.
        """).nullable()
    static let dryRunField = DoorFieldDescriptor.bool("dry_run", """
        true checks this contact's send route end to end without sending anything (agent.verify uses it). Omit to send.
        """).nullable()
    static let waitSecondsField = DoorFieldDescriptor.int("wait_seconds", """
        Wait for a live lane's reply inline, at most 120; 0 sends and continues; expects_reply:false holds at most 2 for its receipt. \
        Omitted, it is 20, or 2 when the contact's last three counted sends got no answer within 20 seconds (wait_detail says so). Async lanes ignore the wait and say \
        wait_ignored:lane_is_async. Timeout keeps the queued receipt; the later answer still arrives once.
        """, minimum: 0).nullable()
    static let conversationIDField = DoorFieldDescriptor.string("conversation_id", """
        Advanced override: exact existing remote conversation identity. Normally omit; the app remembers it. A failed resume never \
        falls back to a fresh conversation. Bots retain their own conversation.
        """).nullable()
    static let messageIDField = DoorFieldDescriptor.string("message_id", """
        Optional caller message identity for coding agents or A2A; NativeAgent accepts a UUID for receipt correlation, not \
        deduplication. Not supported for bot sends. Use returned request identity for recovery.
        """).nullable()
    static let taskIDField = DoorFieldDescriptor.string("task_id", "A2A only: exact task to continue, especially when it needs input.").nullable()
    static let doorFields = [
        agentField, textField, filesField, conversationField, newConversationField, expectsReplyField,
        dryRunField, waitSecondsField, conversationIDField, messageIDField, taskIDField,
    ]
    let agent: String
    let text: String
    let files: [AgentMessageFiles.Attachment]?
    let conversation: String?
    let newConversation: Bool?
    let expectsReply: Bool?
    let dryRun: Bool?
    let waitSeconds: Int?
    let conversationID: String?
    let messageID: String?
    let taskID: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        agent = try door.thingID(Self.agentField) ?? ""
        text = try door.requiredString(Self.textField)
        files = try door.objects(Self.filesField, as: AgentMessageFiles.Attachment.self)
        conversation = try door.string(Self.conversationField)
        newConversation = try door.bool(Self.newConversationField)
        expectsReply = try door.bool(Self.expectsReplyField)
        dryRun = try door.bool(Self.dryRunField)
        waitSeconds = try door.int(Self.waitSecondsField)
        conversationID = try door.string(Self.conversationIDField)
        messageID = try door.string(Self.messageIDField)
        taskID = try door.string(Self.taskIDField)
    }

    var wire: [String: JSONValue] {
        var fields: [String: JSONValue] = [:]
        fields[Self.agentField.name] = .string(agent)
        fields[Self.textField.name] = .string(text)
        fields[Self.filesField.name] = files.map { .array($0.map { .object(["path": .string($0.path)]) }) }
        fields[Self.conversationField.name] = conversation.map(JSONValue.string)
        fields[Self.newConversationField.name] = newConversation.map(JSONValue.bool)
        fields[Self.expectsReplyField.name] = expectsReply.map(JSONValue.bool)
        fields[Self.dryRunField.name] = dryRun.map(JSONValue.bool)
        fields[Self.waitSecondsField.name] = waitSeconds.map { .int(Int64($0)) }
        fields[Self.conversationIDField.name] = conversationID.map(JSONValue.string)
        fields[Self.messageIDField.name] = messageID.map(JSONValue.string)
        fields[Self.taskIDField.name] = taskID.map(JSONValue.string)
        return fields
    }
}
