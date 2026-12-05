// Blueprint: | `ChatContentBlock.swift` | Literal code fences and rendered prose blocks |

/// Identity is deliberately NOT derived from the block's contents: a message can repeat the same prose or the same snippet twice, and content-derived
/// ids would collide inside one `ForEach`. The list is recomputed atomically from a single content string, so positional identity is both correct and
/// stable.
public enum ChatContentBlock: Equatable, Sendable {
    case prose(String)
    case code(language: String?, code: String)
}
