// Blueprint: | `TranscriptReaderRequest.swift` | Transcript reader operation and geometry |

public struct TranscriptReaderRequest: Codable, Sendable, Equatable {
    public var session: String
    public var presentation: String
    public var geometry: TranscriptReaderGeometry
    public var openingParagraphCount: Int
    public var openingMessageID: String?
    public init(session: String, presentation: String, geometry: TranscriptReaderGeometry, openingParagraphCount: Int,
                openingMessageID: String? = nil) {
        self.session = session
        self.presentation = presentation
        self.geometry = geometry
        self.openingParagraphCount = openingParagraphCount
        self.openingMessageID = openingMessageID
    }
}
