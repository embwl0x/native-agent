import Foundation
import MindCore
import NativeAgentCore
import SenseCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `MacChatRetrySnapshot.swift` | `MacChatRetrySnapshot` struct; `capture`, `stillMatchesLocal` |

public protocol MacChatRetryMessage {
    var id: String { get }
    var role: String { get }
    var content: String { get }
    var runId: String? { get }
    var sessionId: String? { get }
    var retryFacts: [String: JSONValue] { get }
    var retryAttachments: [PersistedAttachment] { get }
    var retryUserRowPersisted: Bool? { get }
    var retryInputHadAttachments: Bool? { get }
    var retryOrigin: ChatMessageOrigin? { get }
}

public struct MacChatRetrySnapshot: Equatable, Sendable {
    public let sessionId: String
    public let assistantMessageId: String
    public let priorUserMessageId: String
    public let priorUserText: String
    public let priorUserOrigin: ChatMessageOrigin?
    public let predecessorRelevantMessageId: String?
    public let isSyntheticNotice: Bool
    public let userRowPersisted: Bool
    public let attachments: [PersistedAttachment]

    public static func capture<Message: MacChatRetryMessage>(
        target: Message,
        messages: [Message],
        sessionId: String,
        isSyntheticNotice: Bool
    ) -> Self? {
        guard target.role == "assistant",
              let targetIndex = messages.firstIndex(where: { $0.id == target.id }),
              messages.last(where: { $0.role == "assistant" })?.id == target.id,
              !messages[(targetIndex + 1)...].contains(where: {
                  $0.role == "user" || $0.role == "assistant"
              }) else { return nil }
        let indices: [Int]
        if isSyntheticNotice {
            guard let user = messages[..<targetIndex].lastIndex(where: { $0.role == "user" }) else { return nil }
            indices = [user]
        } else {
            let retry = ExchangeRuns.retry(count: messages.count) { index in
                let row = messages[index]
                let here = row.sessionId == nil || row.sessionId == sessionId
                return .init(role: row.role, run: here ? row.runId : nil, facts: row.retryFacts)
            }
            guard let retry, retry.answer == targetIndex else { return nil }
            indices = retry.questions
        }
        guard let priorUserIndex = indices.first else { return nil }
        let priorUser = messages[priorUserIndex]
        let priorText = indices.map { messages[$0].content }.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        let attachments = indices.flatMap { messages[$0].retryAttachments }
        guard !priorText.isEmpty || !attachments.isEmpty,
              !attachments.isEmpty || target.retryInputHadAttachments != true else { return nil }
        let predecessor = !isSyntheticNotice || target.retryUserRowPersisted != false ? nil : messages[..<priorUserIndex]
            .last(where: { $0.role == "user" || $0.role == "assistant" })?.id
        return Self(
            sessionId: sessionId,
            assistantMessageId: target.id,
            priorUserMessageId: priorUser.id,
            priorUserText: priorText,
            priorUserOrigin: priorUser.retryOrigin,
            predecessorRelevantMessageId: predecessor,
            isSyntheticNotice: isSyntheticNotice,
            userRowPersisted: isSyntheticNotice
                ? (target.retryUserRowPersisted ?? true)
                : true,
            attachments: attachments
        )
    }

    public func stillMatchesLocal<Message: MacChatRetryMessage>(_ messages: [Message]) -> Bool {
        guard let target = messages.first(where: { $0.id == assistantMessageId }) else {
            return false
        }
        return Self.capture(
            target: target,
            messages: messages,
            sessionId: sessionId,
            isSyntheticNotice: isSyntheticNotice
        ) == self
    }

    public func matchesCanonical<Message: MacChatRetryMessage>(_ messages: [Message]) -> Bool {
        if isSyntheticNotice {
            let relevant = messages.filter { $0.role == "user" || $0.role == "assistant" }
            guard !relevant.contains(where: { $0.id == assistantMessageId }) else { return false }
            if userRowPersisted {
                guard let user = relevant.last,
                      user.id == priorUserMessageId,
                      user.role == "user" else { return false }
                return user.content.trimmingCharacters(in: .whitespacesAndNewlines) == priorUserText
                    && user.retryOrigin == priorUserOrigin && user.retryAttachments == attachments
            }
            guard !relevant.contains(where: { $0.id == priorUserMessageId }) else { return false }
            return relevant.last?.id == predecessorRelevantMessageId
                || (relevant.isEmpty && predecessorRelevantMessageId == nil)
        }

        return stillMatchesLocal(messages)
    }
}

extension MacChatRetrySnapshot {
    static func phone(_ intent: ICloudChatReplacementIntent, question: String?, session: String, root: URL) async throws -> Self {
        let failed = ChatOrchestrationError.underlying("That answer no longer matches the question at the end of this chat.")
        guard let read = try await StandingTranscripts.now(session, at: DataRootPaths.liveTranscript(session, in: root)).value?.replay,
              let retry = read.retry(in: session),
              let id = read.messages[retry.answer].savedMessageID,
              UUID(uuidString: NativeAgentEngine.phoneMessageID(id))?.uuidString == intent.assistantMessageID,
              read.messages.lazy.filter({ $0.savedMessageID == id }).prefix(2).count == 1 else { throw failed }
        let messages = try (retry.questions + [retry.answer]).map { index in
            let row = read.messages[index]
            return try TranscriptsFacade.shown(row, from: row.extras, in: session)
        }
        guard let target = messages.last,
              let snapshot = capture(target: target, messages: messages, sessionId: session, isSyntheticNotice: false) else { throw failed }
        if let question {
            guard let sent = UUID(uuidString: question),
                  sent == UUID(uuidString: NativeAgentEngine.phoneMessageID(snapshot.priorUserMessageId)) else { throw failed }
        }
        return snapshot
    }
}
