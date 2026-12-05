import Foundation
import NativeAgentCore
import PersistenceCore
import MindCore
import NativeAgentShared
import ProviderRouting
// Blueprint: | `SwiftNativeChatOrchestrationClient+TranscriptFailures.swift` | Record visible transcript failures and find completed runs |

extension SwiftNativeChatOrchestrationClient {
    func appendFailureMessageIfNeeded(
        sessionId: String,
        runId: String?,
        failure: Error? = nil,
        persona: String?,
        surface: String,
        outcomeContext: TurnContext? = nil,
        outcomeTurnID: String? = nil,
        turn: Turn
    ) async throws {
        let report = failure.flatMap { ProviderFailure.report($0) }
        let canDraft = report?.cause == .refused && report?.work == .nothingRan
            && outcomeContext?.providerId?.isEmpty == false
            && outcomeContext?.modelId.isEmpty == false
        let content: String
        if report?.cause == .refused {
            let route = outcomeContext?.providerId ?? "unknown route"
            let model = outcomeContext?.modelId ?? "unknown model"
            let recovery = ChatThreadKind.transcriptSource(surface: surface) == "app"
                ? "Use Retry draft below, choose another configured model in the chat model picker, then send it."
                : "Choose another configured model for this conversation, then resend your request."
            content = "The \(route) route rejected this request on \(model). "
                + (canDraft
                    ? recovery
                    : "outcome unknown — inspect before retry. Some steps may have run.")
        } else {
            content = report?.userDescription ?? "The reply could not be completed."
        }
        guard let safeSessionId = NativeAgentChatSessionID.normalizedPathComponent(sessionId) else {
            return
        }
        let path = dataRoot
            .appendingPathComponent("chat", isDirectory: true)
            .appendingPathComponent("messages", isDirectory: true)
            .appendingPathComponent("\(safeSessionId).jsonl")
        if let runId, !runId.isEmpty, try await Self.completedAssistantRunIds(path: path).contains(runId) {
            return
        }
        try await appendMessage(
            sessionId: sessionId,
            role: "assistant",
            content: content,
            runId: runId,
            attachments: [],
            persona: persona,
            source: ChatThreadKind.transcriptSource(surface: turn.arrivalSurface(authorizing: surface)),
            outcomeContext: outcomeContext,
            outcomeTurnID: outcomeTurnID,
            responseOutcomeStatus: "failed",
            providerRefusal: report?.cause == .refused,
            providerRefusalDraft: canDraft,
            // Only typed execution evidence can tell the failure card whether repeating the work is safe.
            failureWork: (report?.work ?? .outcomeUnknown).rawValue,
            // Mark the failure as mechanical; provider physiology already owns its lived effect.
            mechanicalRow: .systemRow,
         turn: turn)
    }

    static func shouldPersistFailureMessage(surface: String) -> Bool {
        !["bot"].contains(surface.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    public static func resolveSessionId(_ sessionId: String?) throws -> String {
        // Missing session identity must fail here; generating one would orphan a transcript from its visible conversation.
        guard let raw = sessionId else {
            throw ChatOrchestrationError.underlying("missing chat session id")
        }
        guard let safe = NativeAgentChatSessionID.normalizedPathComponent(raw) else {
            throw ChatOrchestrationError.underlying("invalid chat session id")
        }
        return safe
    }

    static func completedAssistantRunIds(path: URL) async throws -> Set<String> {
        let data: Data
        do { data = try Data(contentsOf: path) }
        catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError { return [] }
        guard let text = String(data: data, encoding: .utf8) else {
            throw ChatOrchestrationError
                .underlying("Completion evidence is not UTF-8: \(path.path). Repair the transcript before deciding whether this run already completed.")
        }
        var completed = Set<String>()
        for (index, rawLine) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            guard !rawLine.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let value: JSONValue
            do { value = try JSONValue.parse(Data(rawLine.utf8)) }
            catch { throw ChatOrchestrationError
                .underlying("""
                    Completion evidence is unreadable at \(path.path):\(index + 1): \(error.localizedDescription). Repair this \
                    row before deduplication.
                    """) }
            guard case .object(let row) = value, case .string? = row["role"] else {
                throw ChatOrchestrationError
                    .underlying("Completion evidence is damaged at \(path.path):\(index + 1); repair the transcript before deduplication.")
            }
            if let run = row["runId"], run.stringValue == nil {
                throw ChatOrchestrationError.underlying("Completion evidence has an invalid runId at \(path.path):\(index + 1).")
            }
            if let cancelled = row["cancelled"], cancelled != .bool(true) && cancelled != .bool(false) {
                throw ChatOrchestrationError.underlying("Completion evidence has invalid cancellation evidence at \(path.path):\(index + 1).")
            }
            guard case .string(let runId)? = row["runId"], !runId.isEmpty,
                  row["role"] == .string("assistant"), row["cancelled"] != .bool(true) else { continue }
            if let metadata = row["metadata"], metadata.objectValue == nil {
                throw ChatOrchestrationError.underlying("Completion evidence has invalid metadata at \(path.path):\(index + 1).")
            }
            if case .object(let metadata)? = row["metadata"],
               metadata["partial"] == .bool(true) || metadata["cancelled"] == .bool(true) { continue }
            if case .string(let content)? = row["content"],
               content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
            completed.insert(runId)
        }
        return completed
    }
}
