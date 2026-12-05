// Blueprint: | `MacAttentionActionPermission.swift` | Mac attention authority verdict for an action |

public enum MacAttentionActionPermission: Sendable, Equatable {
    case allowed
    case refused(reason: String, current: MacAttentionSnapshot?)
}
