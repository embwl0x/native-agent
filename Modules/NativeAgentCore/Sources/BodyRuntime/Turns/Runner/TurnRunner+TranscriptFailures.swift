import Foundation
import NativeAgentCore
import PersistenceCore
import MindCore
import NativeAgentShared
import ProviderRouting
// Blueprint: | `TurnRunner+TranscriptFailures.swift` | Record visible transcript failures and find completed runs |

extension TurnRunner {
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
        let unsent = (failure as? TurnEngineError)?.beforeWork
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
            content = report?.userDescription ?? unsent ?? "The reply could not be completed."
        }
        guard let safeSessionId = NativeAgentChatSessionID.normalizedPathComponent(sessionId) else {
            return
        }
        let path = dataRoot
            .appendingPathComponent("chat", isDirectory: true)
            .appendingPathComponent("messages", isDirectory: true)
            .appendingPathComponent("\(safeSessionId).jsonl")
        if let runId, !runId.isEmpty, try await Self.answered(runId, at: path) {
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
            failureWork: report?.work.rawValue
                ?? (unsent == nil ? ProviderFailure.WorkState.outcomeUnknown.rawValue : ChatTurnFailure.notSentWork),
            mechanicalRow: .systemRow,
         turn: turn)
    }

    static func shouldPersistFailureMessage(surface: String) -> Bool {
        !["bot"].contains(surface.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    public static func resolveSessionId(_ sessionId: String?) throws -> String {
        guard let raw = sessionId else {
            throw ChatOrchestrationError.underlying("missing chat session id")
        }
        guard let safe = NativeAgentChatSessionID.normalizedPathComponent(raw) else {
            throw ChatOrchestrationError.underlying("invalid chat session id")
        }
        return safe
    }

    private static func answered(_ run: String, at path: URL) async throws -> Bool {
        try await StandingTranscripts.saved(at: path).rows.contains { row in
            guard row.role == "assistant", row.savedRunID == run, row.content.trimmedNonEmpty != nil else { return false }
            let fields = try row.opened(), metadata = fields["metadata"]?.objectValue
            return ![fields["cancelled"], metadata?["cancelled"], metadata?["partial"]].contains(.bool(true))
        }
    }
}
