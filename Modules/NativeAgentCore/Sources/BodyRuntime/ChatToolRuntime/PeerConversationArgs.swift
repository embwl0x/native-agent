import PersistenceCore
// Blueprint: | `PeerConversationArgs.swift` | Common message and read arguments |

enum PeerConversationArgs {
    case send(AgentMessageArgs)
    case read(AgentReadArgs)

    var message: AgentMessageArgs? { if case .send(let value) = self { value } else { nil } }
    var reading: AgentReadArgs? { if case .read(let value) = self { value } else { nil } }
    var agent: String? { message?.agent ?? reading?.agent }
    var conversationID: String? { (message?.conversationID ?? reading?.conversationID).flatMap { $0.isEmpty ? nil : $0 } }
    var messageID: String? { (message?.messageID ?? reading?.messageID).flatMap { $0.isEmpty ? nil : $0 } }
    var taskID: String? { (message?.taskID ?? reading?.taskID).flatMap { $0.isEmpty ? nil : $0 } }
    var wire: [String: JSONValue] {
        var fields: [String: JSONValue]
        switch self {
        case .send(let args):
            fields = args.wire
            // A rehearsal skips the session door that takes these off a live send.
            for key in ["dry_run", "conversation", "new_conversation", "wait_seconds"] { fields.removeValue(forKey: key) }
            if args.files?.isEmpty != false { fields.removeValue(forKey: "files") }
        case .read(let args): fields = args.wire
        }
        fields["conversation_id"] = conversationID.map(JSONValue.string)
        fields["message_id"] = messageID.map(JSONValue.string)
        fields["task_id"] = taskID.map(JSONValue.string)
        return fields
    }
}
