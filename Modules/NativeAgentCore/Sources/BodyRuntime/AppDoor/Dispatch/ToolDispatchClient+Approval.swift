import MindCore
import MacNerves
import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
// Blueprint: | `ToolDispatchClient+Approval.swift` | Explain an unrecognized app action before execution or preview |

public extension ToolDispatchClient {
    func unrecognizedAppActionRefusal(tool: String, input: [String: JSONValue], surface: String, turn: Turn,
                                      invocation: ChatToolInvocation) async -> JSONValue? {
        guard tool == "app", case .string(let action)? = input["action"],
              !action.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        do {
            guard try AppActionBinding.action(input: input, turn: turn) == nil else { return nil }
        } catch {
            return nil
        }
        var call = input
        call.removeValue(forKey: "preview")
        call.removeValue(forKey: "args")
        guard let refusal = await preApprovalRefusal(turn: turn, invocation: invocation,
            tool: tool, input: call, surface: surface) else { return nil }
        guard input["preview"] != .bool(true), case .object(var fields) = refusal else { return refusal }
        for key in ["execution", "would_card", "approver"] { fields.removeValue(forKey: key) }
        return ChatToolOutcome.refusedBeforeRunning(.object(fields))
    }
}
