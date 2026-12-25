// Blueprint: | `ConversationFace.swift` | What a conversation is now: its revision, the row being written whole, the newest thing the agent said in it, whether it waits on the user, and its reading state |

public struct ConversationFace: FaceValue {
    public var session: String
    public var state: FaceReadState
    public var revision: ConversationRevision?
    public var writing: HeldRow?
    public var said: SaidWords?
    public var waitingForPerson: Bool?
    public var trouble: Bool
    public var contactName: String?

    public init(session: String, state: FaceReadState, revision: ConversationRevision? = nil, writing: HeldRow? = nil,
                said: SaidWords? = nil, waitingForPerson: Bool? = nil, trouble: Bool = false, contactName: String? = nil) {
        (self.session, self.state, self.revision, self.writing) = (session, state, revision, writing)
        (self.said, self.waitingForPerson, self.trouble, self.contactName) = (said, waitingForPerson, trouble, contactName)
    }
}
