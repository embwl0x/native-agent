// Blueprint: | `Turn+CallLife.swift` | Attach the enclosing call watch to a turn |

private enum EnclosingCallPart: TurnPart { static let unset: TurnDeadline? = nil }

extension Turn {
    public var enclosingCall: TurnDeadline? {
        get { self[EnclosingCallPart.self] }
        set { self[EnclosingCallPart.self] = newValue }
    }
}
