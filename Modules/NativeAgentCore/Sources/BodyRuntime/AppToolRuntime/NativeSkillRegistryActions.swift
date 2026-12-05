import Foundation
import PersistenceCore
import SenseCore
import NativeAgentCore
import MindCore
import MacNerves
// Blueprint: | `NativeSkillRegistryActions.swift` | user-facing enable through `Parts`; `enableSkill` |

public enum NativeSkillRegistryActions {

    /// Keep only the exact reviewedDigest; a version changed since review requires a new decision.
    public static func enableSkill(name: String, dataRoot: URL, reviewedDigest: String?, turn: Turn,
                                   execution: AppActionExecution) async throws {
        let outcome = await Parts(root: dataRoot).enable(name, version: reviewedDigest,
            fullMac: false, ownerAuthorized: true, invocation: execution.partInvocation(turn: turn, surface: "ability.enable"))
        guard outcome.ok else {
            let reply = ToolResult(.object(outcome.fields))
            throw ToolFailureError(outcome.text,
                effects: reply.effects == .some(.none) ? .none : .unknown,
                code: "part_enable_incomplete")
        }
    }
}
