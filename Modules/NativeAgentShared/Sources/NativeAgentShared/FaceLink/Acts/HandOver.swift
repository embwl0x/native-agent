import Foundation
// Blueprint: | `HandOver.swift` | `HandOver`: what the user hands over from outside the app in one arrival, a thing for the hand, its optional screen bounds from the main display’s top left, files and pictures for the tray and a question for an empty field, nothing at all when the user only asks for the chat; `BannerReply`: the words the user typed into a notification, with the conversation and message it names or the notice itself and, when the conversation refused them, why |

public struct HandOver: Codable, Sendable {
    public var thing: InHand?
    public var files: [URL]
    public var pictures: [FaceAttachment]
    public var asking: String?
    public var subject: CGRect?

    public init(thing: InHand? = nil, files: [URL] = [], pictures: [FaceAttachment] = [], asking: String? = nil) {
        self.thing = thing
        self.files = files
        self.pictures = pictures
        self.asking = asking
    }
}

public struct BannerReply: Codable, Sendable {
    public var id: UUID
    public var at: Date
    public var session: String
    public var text: String
    public var alert: InHand
    public var refused: String?

    public init(id: UUID = UUID(), at: Date = Date(), session: String, text: String, alert: InHand) {
        self.id = id
        self.at = at
        self.session = session
        self.text = text
        self.alert = alert
    }
}
