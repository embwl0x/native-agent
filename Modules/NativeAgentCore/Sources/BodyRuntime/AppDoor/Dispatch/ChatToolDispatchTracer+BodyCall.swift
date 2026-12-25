import Dispatch
import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `ChatToolDispatchTracer+BodyCall.swift` | A part the app asks for its value outside any act: what works leaves no act, anything else is recorded |

extension ChatToolDispatchTracer {
    static func bodyCall(_ part: String, _ pipeline: DoorPipeline, tool: String, input: [String: JSONValue], surface: String,
                         turn: Turn, invocation: ChatToolInvocation) async -> JSONValue {
        let dataRoot = pipeline.dataRoot, at = Date(), startNs = DispatchTime.now().uptimeNanoseconds
        var inner = turn
        inner[AbilityStore.RunSteering.self] = .init(id: part, steeredBy: turn.steeringStamp())
        inner[DoorAct.self] = DoorAct(receipt: nil, tool: part)
        if inner.abilityRunSource == nil, inner.personAct == nil { inner.abilityRunSource = .app }
        let held = inner
        let result: JSONValue, threw: Bool
        do {
            result = ChatToolOutcome.normalizedFailure(try await pipeline.checkProvenance(tool: tool, input: input, surface: surface,
                turn: held, invocation: invocation), tool: tool, throughAppDoor: invocation.appDoor != nil)
            threw = false
        } catch {
            result = ChatToolOutcome.failure(error: error, tool: tool)
            threw = true
        }
        return await settleTrace {
            guard !threw, terminalStatus(result, verdict: ToolResult(result).outcome) == "ok" else {
                return await traceUndispatched(turn: held, tool: tool, input: input, surface: surface, result: result, dataRoot: dataRoot,
                    at: at, startNs: startNs, threw: threw)
            }
            return result
        }
    }
}
