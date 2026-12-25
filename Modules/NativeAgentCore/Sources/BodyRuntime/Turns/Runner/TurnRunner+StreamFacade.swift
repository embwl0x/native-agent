import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
import DeskCore
import MindCore
import ProviderRouting
// Blueprint: | `TurnRunner+StreamFacade.swift` | `TurnRunner`,`chatStreamExecution`,`ChatStreamExecution` |

public struct ChatStreamExecution: Sendable {
    public let events: AsyncThrowingStream<TurnStreamEvent, Error>
    private let producer: Task<Result<ChatResponse, any Error>, Never>

    init(
        events: AsyncThrowingStream<TurnStreamEvent, Error>,
        producer: Task<Result<ChatResponse, any Error>, Never>
    ) {
        self.events = events
        self.producer = producer
    }

    public func cancel() { producer.cancel() }
    @discardableResult
    public func waitForProducerTermination() async -> Result<ChatResponse, any Error> { await producer.value }
}

extension TurnRunner {
    public nonisolated func chatStreamExecution(
        message: String,
        sessionId: String?,
        model: String,
        reasoningEffort: String,
        fileAccess: String,
        attachments: [MultimodalAttachment],
        persona: String?,
        surface: String,
        suppressUserAppend: Bool,
        replacementAssistantMessageID: String? = nil,
        consumerRendersInlineCards: Bool = false,
        replyRowID: String? = nil,
        onScreenPreview: (@Sendable (MacScreenPreviewUpdate) async -> Void)? = nil,
        turn: Turn
    ) -> ChatStreamExecution {
        let request = TurnRequest(message: message, sessionID: sessionId, model: model,
            reasoningEffort: reasoningEffort, fileAccess: fileAccess, attachments: attachments,
            persona: persona, surface: surface, suppressUserAppend: suppressUserAppend)
        var held = turn
        held.rows.replacementAssistantMessageID = replacementAssistantMessageID
        held.replyStreamRendersCards = consumerRendersInlineCards
        if let onScreenPreview {
            held.screenPreview = onScreenPreview
            held.stepSights = StepSights(dataRoot: dataRoot)
        }
        held.replyRow = replyRowID.flatMap { row in
            sessionId.map { TurnTraceContext.ReplyRow(turnId: held.id, sessionId: $0, messageId: row) }
        }
        let turn = held
        let (events, continuation) = AsyncThrowingStream<TurnStreamEvent, Error>.makeStream()
        let producer = Task { [self, turn] in
            if surface == "chat", let sessionId, !sessionId.isEmpty {
                await TurnFirstRenderRegistry.shared.register(turnId: turn.id, sessionId: sessionId, surface: surface)
            }
            return await TurnTraceContext.$bus.withValue(turnTraceBus) {
                await TurnTraceContext.$turnId.withValue(turn.id) {
                    await TurnTraceContext.$destinationId.withValue(turn.replyRoute?.destinationId) {
                        await TurnTraceContext.$threadId.withValue(turn.replyRoute?.threadId) {
                            await self.runStream(request: request, continuation: continuation, turn: turn)
                        }
                    }
                }
            }
        }
        return ChatStreamExecution(events: events, producer: producer)
    }

    private func runStream(
        request: TurnRequest,
        continuation: AsyncThrowingStream<TurnStreamEvent, Error>.Continuation,
        turn: Turn
    ) async -> Result<ChatResponse, any Error> {
        let trimmed = request.message.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty && request.attachments.isEmpty {
            continuation.yield(.error("empty_message"))
            continuation.finish()
            return .failure(ChatOrchestrationError.emptyMessage)
        }
        let execution: StructuredChatExecution
        let runID = turn.run
        let lease = request.sessionID.map {
            SessionTurnDelivery.mount(dataRoot: dataRoot, sessionID: $0, runID: runID,
                recipient: .init(progress: { event in continuation.yield(event) }))
        }
        defer {
            if let session = request.sessionID, let lease {
                SessionTurnDelivery.unmount(dataRoot: dataRoot, sessionID: session, runID: runID, lease: lease)
            }
        }
        do {
            execution = try await chatExecution(
                message: request.message,
                sessionId: request.sessionID,
                model: request.model,
                reasoningEffort: request.reasoningEffort,
                fileAccess: request.fileAccess,
                attachments: request.attachments,
                persona: request.persona,
                surface: request.surface,
                suppressUserAppend: request.suppressUserAppend,
                progress: nil, turn: turn)
        } catch {
            continuation.finish(throwing: ProviderFailure.report(error) ?? error)
            return .failure(error)
        }
        do {
            let turn = try execution.turn.get()
            continuation.yield(.final(turn))
        } catch let e as ChatOrchestrationError {
            switch e {
            case .emptyMessage:
                continuation.yield(.error("empty_message"))
            default:
                continuation.yield(.error((e as LocalizedError).errorDescription ?? String(describing: e)))
            }
        } catch {
            continuation.finish(throwing: ProviderFailure.report(error) ?? error)
            return .success(execution.response)
        }
        continuation.finish()
        return .success(execution.response)
    }
}
