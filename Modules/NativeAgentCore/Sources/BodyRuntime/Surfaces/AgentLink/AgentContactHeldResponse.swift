import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `AgentContactHeldResponse.swift` | Retained held-message claim projected onto the successful response. |

struct AgentContactHeldResponse: Sendable {
    private let drain: AgentConversationStore.HeldDrain
    private let conversation: String
    var settle: @Sendable (Bool) -> Void { drain.settle }
    var mcp: NativeAgentMCPWire.Held { (Self.messages(drain.taken, conversation: conversation), drain.remaining) }

    init(principal: AgentBridgePrincipal, dataRoot: URL, via door: String, conversation: String? = nil) throws {
        let conversation = conversation ?? principal.conversationID(protocolName: "mcp") ?? ""
        self.conversation = conversation
        guard let peer = principal.peerID else { drain = .nothing; return }
        drain = try AgentConversationStore(dataRoot: dataRoot).drainHeld(peer: peer, conversation: conversation,
            name: principal.displayName ?? principal.id, via: door) {
            NativeAgentMCPWire.heldFits(Self.messages($0, conversation: conversation))
        }
    }

    private static func messages(_ items: [AgentConversationStore.Held], conversation: String) -> [[String: String]] {
        items.map {
            var message = ["at": NativeTimestampFormat.plainZulu($0.at), "text": $0.text, "conversation_id": $0.conversation ?? conversation,
                "conversation_name": $0.name]
            message["reply_to"] = $0.replyTo
            return message
        }
    }

    func adding(to object: [String: Any]) -> [String: Any] {
        guard !drain.taken.isEmpty || drain.remaining > 0 else { return object }
        var result = object
        result["held_messages"] = Self.messages(drain.taken, conversation: conversation)
        result["held_remaining"] = drain.remaining
        return result
    }

    var metadata: JSONValue {
        guard !drain.taken.isEmpty || drain.remaining > 0 else { return .object([:]) }
        return JSONValue(fromFoundation: ["nativeagent.held_messages": Self.messages(drain.taken, conversation: conversation),
            "nativeagent.held_remaining": drain.remaining])
    }

    static func failure(_ error: Error, dataRoot: URL) -> [String: Any] {
        ["error": "held_message_drain_failed", "source": AgentConversationStore(dataRoot: dataRoot).fileURL.path,
            "detail": NativeAgentSecretRedactor.redactText(error.localizedDescription)]
    }
}
