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
}
