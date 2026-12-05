import Foundation
// Blueprint: | `DeskPaletteFace.swift` | Desk search rows, commands and readback |

public struct DeskPaletteFace: FaceValue {
    public var view: UUID
    public var query: String
    public var rows: [PartFace.Row]
    public var commands: [DeskCommandRequest]
    public var selectedHandle: String?
    public var state: FaceReadState
    public init(view: UUID, query: String, rows: [PartFace.Row], commands: [DeskCommandRequest], state: FaceReadState,
                selectedHandle: String? = nil) {
        self.view = view
        self.query = query
        self.rows = rows
        self.commands = commands
        self.selectedHandle = selectedHandle
        self.state = state
    }
}
