import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
// Blueprint: | `TurnRunner+ToolReceipts.swift` | `ToolReceipt`, `ToolProgress`; `TurnRunner.persistToolReceipt` |

struct ToolReceipt: Sendable {
    let turn: Turn
    let checkpoint: TurnCheckpointWriter?
    let invocationID: String
    let toolName: String
    let input: JSONValue
    let ranCall: (tool: String, input: [String: JSONValue])
    let output: JSONValue
    let ok: Bool
    let cognitiveOutput: JSONValue
}

public struct ToolProgress: Sendable {
    public init(_ sink: @escaping TurnEventSink) {
        self.sink = { event, _, _ in await sink(event) }
    }
    init(_ sink: @escaping @Sendable (TurnStreamEvent, ToolReceipt?, String?) async -> Void) {
        self.sink = sink
    }
    let sink: @Sendable (TurnStreamEvent, ToolReceipt?, String?) async -> Void
    func callAsFunction(_ event: TurnStreamEvent, receipt: ToolReceipt? = nil,
                        invocationID: String? = nil) async {
        await sink(event, receipt, invocationID)
    }
}

extension TurnRunner {
    func persistToolReceipt(_ receipt: ToolReceipt, sessionId: String, runId: String, surface: String,
                            onNotice: @escaping @Sendable (String, String) async -> Void) async {
        do {
            let whole = try await appendToolMessage(
                sessionId: sessionId,
                runId: runId,
                toolName: receipt.toolName,
                invocationID: receipt.invocationID,
                input: receipt.input,
                ranCall: receipt.ranCall,
                result: receipt.output,
                ok: receipt.ok,
                cognitiveResult: ChatToolOutcome.cognitiveResult(
                    tool: receipt.ranCall.tool,
                    output: receipt.cognitiveOutput
                ),
                source: ChatThreadKind.transcriptSource(surface: receipt.turn.arrivalSurface(authorizing: surface)), turn: receipt.turn
            )
            let kept = await receipt.checkpoint?.receiptWritten(receipt.invocationID, turn: receipt.turn) == true
            AgentJobs.received(receipt.turn, invocation: receipt.invocationID, kept: whole && kept && receipt.ok,
                session: sessionId, surface: surface, dataRoot: dataRoot)
            await HeldSends.received(receipt.turn, invocation: receipt.invocationID, kept: whole && kept && receipt.ok,
                session: sessionId, dataRoot: dataRoot)
        } catch {
            await Self.reportTranscriptWriteFailure(
                label: "appendToolMessage(\(receipt.toolName))",
                path: dataRoot,
                error: error,
                userText: "Couldn't save the receipt or restart checkpoint for tool '\(receipt.toolName)'; inspect the saved transcript before repeating it.",
                onNotice: onNotice,
                turn: receipt.turn)
        }
    }
}
