import NativeAgentCore
// Blueprint: | `Turn+Make.swift` | Turn-held count of user edits |

private enum PersonEditPart: TurnPart { static let unset: Int? = nil }

extension Turn {
    public var personEditOf: Int? {
        get { self[PersonEditPart.self] }
        set { self[PersonEditPart.self] = newValue }
    }
}
