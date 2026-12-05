import SenseCore
import MacNerves
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AppToolExecutor+ScriptHost.swift` | Bind an app turn to the script host |

extension AppToolExecutor {
    static func doorCall() -> AppScriptRunner.Perform {
        return { input, turn, execution in
            guard let reentry = execution.perform else { return Self.failure("door_unavailable",
                "An authored app call needs the originating turn's gate chain.") }
            do { return try await reentry("app", input, turn, execution) }
            catch { return ChatToolOutcome.failure(error: error, tool: "app") }
        }
    }

    public static func authoredProgramHost(dataRoot: URL, jobStore: AgentJobStore, turn: Turn?, execution: AppActionExecution,
        reach: (@Sendable (String, JSONValue, Turn) async throws -> JSONValue)? = nil,
        admit: @escaping @Sendable (String, [String: JSONValue], OwnedProgramExecution, (
            @Sendable () async throws -> JSONValue)?) async -> JSONValue?) -> any OwnedProgramToolHost {
        AppScriptRunner.Host(call: doorCall(), reach: reach ?? AppScriptRunner.Host.unwiredReach, dataRoot: dataRoot, jobStore: jobStore, execution: execution,
                             catalogTurn: turn, admit: admit)
    }
}
