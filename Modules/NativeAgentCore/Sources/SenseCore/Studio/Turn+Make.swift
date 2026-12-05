import NativeAgentCore
// Blueprint: | `Turn+Make.swift` | Turn-held count of user edits |

private enum PersonEditPart: TurnPart { static let unset: Int? = nil }

extension Turn {
    /// The Make version the user's own tap edited (a table saved from the window); make.add lays the edit as that version's successor.
    /// Only the stem sets it, through `ToolsFacade.personTap`.
    public var personEditOf: Int? {
        get { self[PersonEditPart.self] }
        set { self[PersonEditPart.self] = newValue }
    }
}
