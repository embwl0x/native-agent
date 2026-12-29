import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import MindCore
import ProviderRouting
import MacNerves
import SenseCore
// Blueprint: | `ChatOrchestrationClient+Types.swift` | Chat response, orchestration errors, sink aliases and enqueue receipt |


public enum ChatOrchestrationError: Error, LocalizedError, Equatable {
    case emptyMessage
    case underlying(String)
    case helperModelChoice(sessionID: String, reason: String, message: String)

    public var errorDescription: String? {
        switch self {
        case .emptyMessage:
            return "chat: message body must contain non-whitespace content"
        case .underlying(let message):
            return "chat: \(message)"
        case .helperModelChoice(_, _, let message):
            return message
        }
    }
}

public struct ChatResponse: Sendable, Codable, Equatable {
    public var runId: String
    public var model: String
    public var requestedModel: String?
    public var reasoningEffort: String?
    public var output: String
    public var sessionId: String?
    public var personaFingerprint: String?
    public var contextFingerprint: String?
    public var message: HistoryChatMessage?
    public var messages: [HistoryChatMessage]?
    public var attachments: [MultimodalAttachment]?
    public var providerCallCount: Int?
    public var runtimeStatus: String? = nil
    public var terminalState: TurnEngineResult.TerminalState? = nil
    public var statusDetail: String? = nil
    public var pendingApprovalID: String? = nil
    public var workingCommentaryCharacters: Int? = nil

    public var isSilentCompletion: Bool {
        terminalState == .completed && output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && attachments?.isEmpty != false
    }

    var hasCompletedReport: Bool {
        terminalState == .completed && (attachments?.isEmpty == false ||
            Self.answerOnly(output, workingCommentaryCharacters: workingCommentaryCharacters).contains { !$0.isWhitespace })
    }

    public static func answerOnly(_ reply: String, workingCommentaryCharacters: Int?) -> String {
        guard let cut = workingCommentaryCharacters else { return reply }
        guard cut >= 0, cut <= reply.count else { return "" }
        return String(reply.dropFirst(cut)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public init(
        runId: String,
        model: String,
        requestedModel: String? = nil,
        reasoningEffort: String? = nil,
        output: String,
        sessionId: String? = nil,
        personaFingerprint: String? = nil,
        contextFingerprint: String? = nil,
        message: HistoryChatMessage? = nil,
        messages: [HistoryChatMessage]? = nil,
        attachments: [MultimodalAttachment]? = nil,
        providerCallCount: Int? = nil,
        terminalState: TurnEngineResult.TerminalState? = nil
    ) {
        self.runId = runId
        self.model = model
        self.requestedModel = requestedModel
        self.reasoningEffort = reasoningEffort
        self.output = output
        self.sessionId = sessionId
        self.personaFingerprint = personaFingerprint
        self.contextFingerprint = contextFingerprint
        self.message = message
        self.messages = messages
        self.attachments = attachments
        self.providerCallCount = providerCallCount
        self.terminalState = terminalState
    }
}

extension HistoryChatMessage: Equatable {
    public static func == (lhs: HistoryChatMessage, rhs: HistoryChatMessage) -> Bool {
        return lhs.role == rhs.role
            && lhs.content == rhs.content
            && lhs.timestamp == rhs.timestamp
    }
}

public typealias MultimodalAttachment = NativeAgentShared.MultimodalAttachment

public typealias TurnEventSink = @Sendable (TurnStreamEvent) async -> Void

public struct EnqueuedUserMessage: Sendable {
    public let sessionId: String
    public let runId: String

    public init(sessionId: String, runId: String) {
        self.sessionId = sessionId
        self.runId = runId
    }
}
