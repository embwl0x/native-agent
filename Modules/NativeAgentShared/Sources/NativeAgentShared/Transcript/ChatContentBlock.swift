// Blueprint: | `ChatContentBlock.swift` | Literal code fences and rendered prose blocks |

public enum ChatContentBlock: Equatable, Sendable {
    case prose(String)
    case code(language: String?, code: String)
}
