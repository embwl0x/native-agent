import Foundation
// Blueprint: | `ChatHistorySessionMetadata.swift` | Shared session metadata value |

struct ChatHistorySessionMetadata: Sendable {
    var title: String?
    var createdAt: String?
    var messageCount: Int?
    var archived: Bool

    static func missingLive(_ sessions: [String: Self], files: [(String, URL)], archived: [String: [URL]]) -> Set<String> {
        var expected = Set(sessions.compactMap { id, session in
            !session.archived && (session.messageCount ?? 0) > 0 ? id : nil
        })
        for (id, file) in files where archived[id]?.contains(file) != true { expected.remove(id) }
        return expected
    }
}
