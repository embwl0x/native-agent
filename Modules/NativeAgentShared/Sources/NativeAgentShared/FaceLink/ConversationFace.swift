// Blueprint: | `ConversationFace.swift` | Selected conversation, reply target and startup state |

public struct ConversationFace: FaceValue {
    public var session: String
    public var state: FaceReadState
    public var actions: [MessageActionFace]
    public var attachments: [FaceResolvedAttachment]
    public var waitingForPerson: Bool?
    public var visibleReply: VisibleReplyTarget?
    public var contactName: String?
    public init(session: String, state: FaceReadState, actions: [MessageActionFace], attachments: [FaceResolvedAttachment],
                waitingForPerson: Bool? = nil, visibleReply: VisibleReplyTarget? = nil) {
        self.session = session
        self.state = state
        self.actions = actions
        self.attachments = attachments
        self.waitingForPerson = waitingForPerson
        self.visibleReply = visibleReply
    }
}
