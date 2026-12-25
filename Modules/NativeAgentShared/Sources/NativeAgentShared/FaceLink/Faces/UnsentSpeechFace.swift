import Foundation
// Blueprint: | `UnsentSpeechFace.swift` | Words said into a conversation that could not be sent, each with its real reason; `text` is what is saved and `correction` what the user has written over it that is not saved, with why |

public struct UnsentSpeechFace: FaceValue {
    public struct Correction: Codable, Sendable, Equatable {
        public var text: String
        public var issue: String?
        public init(text: String, issue: String? = nil) { self.text = text; self.issue = issue }
    }
    public struct Row: Codable, Sendable, Equatable, Identifiable {
        public let id: UUID
        public let session: String
        public var text: String
        public var reason: String
        public let hasRecording: Bool
        public var correction: Correction?
        public init(id: UUID, session: String, text: String, reason: String, hasRecording: Bool) {
            self.id = id
            self.session = session
            self.text = text
            self.reason = reason
            self.hasRecording = hasRecording
        }
    }
    public var rows: [Row]
    public init(rows: [Row]) { self.rows = rows }
}
