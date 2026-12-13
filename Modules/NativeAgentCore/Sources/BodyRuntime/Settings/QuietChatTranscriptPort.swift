import NativeAgentShared
// Blueprint: | `QuietChatTranscriptPort.swift` | Mounted chat transcript reads |

@MainActor
public protocol QuietChatTranscriptPort: MacChatSessionStore {
    associatedtype Message: MacChatRetryMessage, ChatTurnFailureMessage, Sendable
    func structureVersion(for sessionId: String) -> UInt64
    func setMessages(_ messages: [Message], for sessionId: String)
    func loadMessages(sessionId: String, cached: Bool) async throws -> [Message]
    func listArchived() async throws -> [NativeAgentShared.ChatSession]
}
