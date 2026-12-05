import DeskCore
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MacInjectionApprovalDigest.swift` | Digest the redacted Mac operation shown for approval |

/// Bind approval to the redacted body the user saw; separately bind the capability to the rehydrated body that executes.
public enum MacInjectionApprovalDigest {
    public static func digest(tool: String, input: [String: JSONValue], turn: Turn?) -> String? {
        let action = MacInjectionToolNames.action(forTool: tool)
            ?? MacInjectionArgRedaction.normalized(tool)
        let redacted = MacInjectionArgRedaction.redacted(tool: tool, input: input, turn: turn)
        return MacInjectionCapability.bodyDigest(action: action, body: redacted)
    }
}
