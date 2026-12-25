import Foundation
// Blueprint: | `FaceThreadLine.swift` | Contact thread line identity, speaker, text, date, the standing of a sent message and the saved entry of a helper reply |

public struct FaceThreadLine: Codable, Sendable, Equatable {
    public var id: String
    public var speaker: String
    public var text: String
    public var date: Date?
    public var standing: ContactMessageStanding?
    public var helperEntry: String?
    public init(id: String, speaker: String, text: String, date: Date?, standing: ContactMessageStanding? = nil) {
        self.id = id
        self.speaker = speaker
        self.text = text
        self.date = date
        self.standing = standing
    }
}
