import MacNerves
import NativeAgentCore
import NativeAgentShared
import Foundation
import PersistenceCore
import SenseCore
import MindCore
// Blueprint: | `MacAssistantParts.swift` | Admit local assistant parts |

enum MacAssistantParts {
    static func dueReminders(input: [String: JSONValue], dataRoot: URL, turn: Turn,
                             context: MacOperationContext) async throws -> JSONValue {
        let invocation = ChatToolInvocation().serving(mac: context)
        let execution = AppActionExecution(invocation: invocation, deadlines: invocation.deadlines,
            turnWork: .init(toolInvocation: invocation))
        return try await NativeAgentEngine.forRoot(dataRoot).withPartDoor(
            envelope: TurnEnvelope.current(turn: turn, surface: "chat"), fileAccess: turn.fileAccess ?? "auto",
            turn: turn, execution: execution) { door in
            try await LocalPIMConnectorActions.remindersListDueToday(input: input, dataRoot: dataRoot, invocation: door.invocation)
        }
    }

    static func verb(_ action: String, input: [String: JSONValue], dataRoot: URL, envelope: TurnEnvelope, turn: Turn? = nil) async throws -> JSONValue {
        try await NativeAgentEngine.forRoot(dataRoot).withPartDoor(envelope: envelope, fileAccess: turn?.fileAccess ?? "auto", turn: turn) { door in
            CanonicalToolNameDispatcher.actionResult(try await door.perform("app", ["action": .string(action), "args": .object(input)]), action: action)
        }
    }

    static func watchCatalog(dataRoot: URL) async throws -> MacAssistantWatchCatalog {
        try await read(id: "mac-watch-catalog", dataRoot: dataRoot, as: MacAssistantWatchCatalog.self)
    }

    static func read<Value: Codable & Sendable>(id: String, dataRoot: URL, as type: Value.Type) async throws -> Value {
        try await NativeAgentEngine.forRoot(dataRoot).withPartDoor(envelope: .native("connectors:" + id), fileAccess: "read_only") { door in
            switch await Parts(root: dataRoot).call(id: id, input: .object([:]), within: .init(actions: [], capabilities: []),
                invocation: door.invocation, as: type) {
            case .success(let value): return value
            case .failure(let error): throw error
            }
        }
    }
}
