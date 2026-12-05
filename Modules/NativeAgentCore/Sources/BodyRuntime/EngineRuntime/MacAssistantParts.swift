import MacNerves
import NativeAgentCore
import NativeAgentShared
import Foundation
import PersistenceCore
import SenseCore
import MindCore
// Blueprint: | `MacAssistantParts.swift` | Admit local assistant parts and project native recovery wording |

/// The catalog is data: a status read must never create a schedule.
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

    /// Admitting a part does not admit its effects; each effect needs its own originating gate chain.
    static func read<Value: Codable & Sendable>(id: String, dataRoot: URL, as type: Value.Type) async throws -> Value {
        try await NativeAgentEngine.forRoot(dataRoot).withPartDoor(envelope: .native("connectors:" + id), fileAccess: "read_only") { door in
            switch await Parts(root: dataRoot).call(id: id, input: .object([:]), within: .init(actions: [], capabilities: []),
                invocation: door.invocation, as: type) {
            case .success(let value): return value
            case .failure(let error): throw error
            }
        }
    }

    /// Parts supply words only; native status, reason, identity and effect evidence remain authoritative.
    static func recover(_ result: JSONValue, integration: String, dataRoot: URL) async -> JSONValue {
        func project(_ value: JSONValue, words: [String: String]) -> (value: JSONValue, needsWords: Bool) {
            let reply = ToolResult(value)
            guard case .object(var fields) = reply.payload else { return (reply.payload, false) }
            var needsWords = false
            if fields["status"]?.stringValue == reply.status, reply.said("failed"), fields["integration"] == .string(integration),
               case .string(let reason)? = fields["reason"] {
                needsWords = true
                if let message = words[reason] { fields["message"] = .string(message) }
            }
            if case .array(let items)? = fields["items"] {
                fields["items"] = .array(items.map { item in
                    let child = project(item, words: words); needsWords = needsWords || child.needsWords
                    return child.value
                })
            }
            if case .object(let actions)? = fields["actions"] {
                fields["actions"] = .object(actions.mapValues { action in
                    let child = project(action, words: words); needsWords = needsWords || child.needsWords
                    return child.value
                })
            }
            return (.object(fields), needsWords)
        }
        guard project(result, words: [:]).needsWords else { return result }
        do {
            let words = try await read(id: integration + "-recovery", dataRoot: dataRoot, as: [String: String].self)
            return project(result, words: words).value
        } catch {
            // A wording failure cannot erase or reinterpret an operation's effects.
            guard case .object(var fields) = result else { return result }
            fields["recovery_error"] = .object(["code": .string((error as? PartCallError)?.code ?? "failed"),
                "message": .string(error.localizedDescription)])
            return .object(fields)
        }
    }
}
