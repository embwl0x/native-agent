// Blueprint: | `MacAttentionActionPermission.swift` | Mac attention authority verdict for an action |

public enum MacAttentionActionPermission: Sendable, Equatable {
    public enum Refusal: String, Sendable {
        case sessionRequired = "attention_session_required"
        case takeover = "yielded_to_user"
        case sceneChanged = "refresh_required"
        case deadline = "timed_out"
        case cancelled = "cancelled"
    }

    case allowed
    case refused(Refusal, message: String, current: MacAttentionSnapshot?)
}
