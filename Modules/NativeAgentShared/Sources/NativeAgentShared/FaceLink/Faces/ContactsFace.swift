// Blueprint: | `ContactsFace.swift` | Contact inventory and reading state |

public struct ContactsFace: FaceValue {
    public var contacts: [FaceContact]
    public var state: FaceReadState
    public init(contacts: [FaceContact], state: FaceReadState) {
        self.contacts = contacts
        self.state = state
    }
}
