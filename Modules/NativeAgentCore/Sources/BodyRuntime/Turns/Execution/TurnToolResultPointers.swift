import Foundation
import NativeAgentCore
import PersistenceCore
import ProviderRouting
import SenseCore
// Blueprint: | `TurnToolResultPointers.swift` | Keep the prepared messages and their size together through fitting. Replace only overflowing tool results with pointers to their exact retained bytes |

enum TurnToolResultPointers {
    struct Candidate: Sendable {
        let wire: [LLMMessage]
        let base: SessionContextRequest
    }

    static func fit(_ conversation: [LLMMessage], window: Int, dataRoot: URL, surface: String, sessionID: String?, turn: Turn,
                    prepare: @Sendable ([LLMMessage]) throws -> Candidate,
                    measure: @Sendable (Candidate) async throws -> SessionContextMeasurement
    ) async throws -> (conversation: [LLMMessage], candidate: Candidate, pointerChecks: Int) {
        func fits(_ size: SessionContextMeasurement) -> Bool {
            size.tokens <= ContextBudgetPolicy.physicalInputTokens(windowTokens: window, outputTokens: size.outputTokens)
        }
        var candidate = try prepare(conversation)
        guard let start = conversation.firstIndex(where: { message in
            message.content.contains { if case .toolResult = $0 { true } else { false } }
        }) else { return (conversation, candidate, 0) }
        let before = try await measure(candidate)
        guard !fits(before) else { return (conversation, candidate, 1) }
        var fitted = conversation
        var after = before
        var replaced = 0
        messages: for index in start..<fitted.endIndex {
            var blocks = fitted[index].content
            for blockIndex in blocks.indices {
                guard case .toolResult(let id, let body, let isError) = blocks[blockIndex] else { continue }
                let view = await ProviderToolResultPage.project(toolName: "tool_result", content: body,
                    dataRoot: dataRoot, turn: turn,
                    originalResultClass: .unknown,
                    appDoor: true, inlineLimit: 0, includeSections: false)
                if view.failed { throw ToolFailureError(view.content, effects: .unknown) }
                let pointer = view.content
                guard pointer.count < body.count else { continue }
                blocks[blockIndex] = .toolResult(toolUseId: id, content: pointer, isError: isError)
                fitted[index] = LLMMessage(role: fitted[index].role, content: blocks)
                replaced += 1
                candidate = try prepare(fitted)
                after = try await measure(candidate)
                if fits(after) { break messages }
            }
        }
        if replaced > 0 {
            TurnTraceBus.fireFromContext(kind: "context.tool_result.pointer", sessionId: sessionID, surface: surface, payload: .object([
                "replacedBodies": .int(Int64(replaced)), "inputTokensBefore": .int(Int64(before.tokens)),
                "inputTokensAfter": .int(Int64(after.tokens)), "windowTokens": .int(Int64(window))
            ]), turn: turn)
        }
        return (fitted, candidate, replaced + 1)
    }
}
