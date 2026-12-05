import Foundation
// Blueprint: | `ChatTranscriptSnapshot.swift` | Published conversation, generation and paging |

public struct ChatTranscriptSnapshot: Identifiable, Codable, Hashable, Sendable {
    public var id: String { sessionId }
    public var sessionId: String
    public var messages: [ChatMessageRecord]
    public var readError: String? = nil
    /// The Mac write/clear counter authorizes empty transcripts.
    public var transcriptGeneration: Int? = nil
    /// The Mac holds rows older than this window.
    public var hasOlder: Bool? = nil
    /// Reading copies beside the transcript, never canonical chat messages.
    public var otherRooms: [OtherRoomExchange]? = nil
    public init(sessionId: String, messages: [ChatMessageRecord], transcriptGeneration: Int?, hasOlder: Bool = false) {
        self.sessionId = sessionId; self.messages = messages
        self.transcriptGeneration = transcriptGeneration; self.hasOlder = hasOlder
    }
    private enum CodingKeys: String, CodingKey {
        case sessionId, messages, readError, transcriptGeneration, hasOlder, otherRooms
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessionId = try c.decode(String.self, forKey: .sessionId)
        guard !sessionId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .sessionId, in: c, debugDescription: "Transcript snapshot has no session identity")
        }
        messages = try c.decode([ChatMessageRecord].self, forKey: .messages)
        readError = try c.decodeIfPresent(String.self, forKey: .readError)
        if readError == nil {
            transcriptGeneration = try c.decode(Int.self, forKey: .transcriptGeneration)
            hasOlder = try c.decode(Bool.self, forKey: .hasOlder)
        } else {
            // An explicitly unavailable projection makes no claim about its generation or paging. It cannot authorize clearing local rows.
            transcriptGeneration = try c.decodeIfPresent(Int.self, forKey: .transcriptGeneration)
            hasOlder = try c.decodeIfPresent(Bool.self, forKey: .hasOlder)
        }
        otherRooms = try c.decodeIfPresent([OtherRoomExchange].self, forKey: .otherRooms)
    }
    public func omittingAttachmentPreviews() -> Self {
        var copy = self
        for index in copy.messages.indices { copy.messages[index].omitAttachmentPreviews() }
        return copy
    }
}
