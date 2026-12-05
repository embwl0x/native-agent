// Blueprint: | `ContactThreadFace.swift` | Contact thread lines, pending flight and commands |

public struct ContactThreadFace: FaceValue {
    public var contact: String
    public var lines: [FaceThreadLine]
    public var linkedSessions: [String]
    public var partialReply: String?
    public var flight: FaceContactFlight?
    public var waiting: [PartFace.Row]
    public var queued: [PartFace.Row]
    public var commands: [String: FaceContactThreadCommand]
    public var label: String?
    public var subtitle: String?
    public var sendRestriction: String?
    public var receipt: String?
    public var emptyText: String?
    public var state: FaceReadState
    public init(contact: String, lines: [FaceThreadLine], linkedSessions: [String], partialReply: String?, flight: FaceContactFlight?,
                waiting: [PartFace.Row], queued: [PartFace.Row], state: FaceReadState,
                commands: [String: FaceContactThreadCommand] = [:], label: String? = nil, subtitle: String? = nil, sendRestriction: String? = nil,
                receipt: String? = nil, emptyText: String? = nil) {
        self.contact = contact
        self.lines = lines
        self.linkedSessions = linkedSessions
        self.partialReply = partialReply
        self.flight = flight
        self.waiting = waiting
        self.queued = queued
        self.commands = commands
        self.label = label
        self.subtitle = subtitle
        self.sendRestriction = sendRestriction
        self.receipt = receipt
        self.emptyText = emptyText
        self.state = state
    }
}
