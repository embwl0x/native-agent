// Blueprint: | `MacActScrollDirection.swift` | Closed-loop Mac scroll direction vocabulary |

public enum MacActScrollDirection: String, Sendable, Equatable, CaseIterable {
    case up, down, left, right

    var isHorizontal: Bool { self == .left || self == .right }
}
