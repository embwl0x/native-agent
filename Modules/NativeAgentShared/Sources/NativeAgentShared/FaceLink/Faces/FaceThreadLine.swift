import Foundation
// Blueprint: | `FaceThreadLine.swift` | Contact thread line identity, speaker, text and date |

public struct FaceThreadLine: Codable, Sendable, Equatable {
    public var id: String
    public var speaker: String
    public var text: String
    public var date: Date?
    public init(id: String, speaker: String, text: String, date: Date?) {
        self.id = id
        self.speaker = speaker
        self.text = text
        self.date = date
    }
}
