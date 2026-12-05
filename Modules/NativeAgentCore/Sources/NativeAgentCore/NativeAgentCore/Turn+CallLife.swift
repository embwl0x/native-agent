// Blueprint: | `Turn+CallLife.swift` | Attach the enclosing call watch to a turn |

private enum EnclosingCallPart: TurnPart { static let unset: TurnDeadline? = nil }

extension Turn {
    /// The watch of the call this turn's work runs inside. A turn derived from it (a helper, a part's thought) carries it, so that turn's
    /// output and completed calls are life of the call that started it, and an owner serving the turn can attach what the call waits on.
    public var enclosingCall: TurnDeadline? {
        get { self[EnclosingCallPart.self] }
        set { self[EnclosingCallPart.self] = newValue }
    }
}
