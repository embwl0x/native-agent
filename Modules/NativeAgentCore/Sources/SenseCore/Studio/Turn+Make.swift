import NativeAgentCore
// Blueprint: | `Turn+Make.swift` | Turn-held edit the user made by hand: the version it was made from and its own id |

private enum PersonEditPart: TurnPart { static let unset: MakeStudio.PersonEdit? = nil }

extension Turn {
    public var personEdit: MakeStudio.PersonEdit? {
        get { self[PersonEditPart.self] }
        set { self[PersonEditPart.self] = newValue }
    }
}
