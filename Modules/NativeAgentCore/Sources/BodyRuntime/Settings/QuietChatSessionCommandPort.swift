import Foundation
import NativeAgentCore
import NativeAgentShared
import SenseCore
// Blueprint: | `QuietChatSessionCommandPort.swift` | Mounted chat-session command interface |

@MainActor
public protocol QuietChatSessionCommandPort: MacChatTurnPresentationPort {
    associatedtype Transcript: QuietChatTranscriptPort
    var chatCommandTranscripts: Transcript { get }
    var chatSessionTransactions: MacChatSessionTransactions { get }
    var dataRootOverride: URL? { get }
    var chatModel: String { get }
    var chatProvider: String { get }
    var statusForAgent: String { get }
    var otherRunningChatSessionIDs: [String] { get }
    var quietPinnedChatSessionIDs: [String] { get }
    func selectChatSession(_ row: NativeAgentShared.ChatSession) async
    func renameChatSession(id: String, title: String) async
    func pinChatSessionForDetachedWindow(_ sessionId: String) async -> Bool
    func unpinQuietChatSession(_ sessionId: String) async -> Bool?
    func clearQuietChatMessages(sessionId: String) async -> (succeeded: Bool, agentMessage: String)
    func archiveQuietChat(sessionId: String) async -> (succeeded: Bool, agentMessage: String)
    func exportQuietChat(session: NativeAgentShared.ChatSession?, sessionId: String, messages: [Transcript.Message]) async throws -> ChatExportResult
    func publishChatSnapshot()
    func isQuietSyntheticNotice(_ message: Transcript.Message) -> Bool
    func regenerateAssistantMessage(_ message: Transcript.Message, parent: Turn) async
}
