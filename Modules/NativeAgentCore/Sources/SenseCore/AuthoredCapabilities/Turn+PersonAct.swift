import NativeAgentCore
// Blueprint: | `Turn+PersonAct.swift` | Turn-held user act and approval card cause |

private enum PersonActPart: TurnPart { static let unset: PersonAct? = nil }

private enum CardCausePart: TurnPart { static let unset: CardCause? = nil }

extension Turn {
    public var personAct: PersonAct? {
        get { self[PersonActPart.self] }
        set { self[PersonActPart.self] = newValue }
    }
    public var cardCause: CardCause? {
        get { self[CardCausePart.self] }
        set { self[CardCausePart.self] = newValue }
    }
}
