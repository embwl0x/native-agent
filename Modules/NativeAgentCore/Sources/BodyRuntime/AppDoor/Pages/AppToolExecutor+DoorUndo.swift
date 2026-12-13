import SenseCore
import MacNerves
import Foundation
import PersistenceCore
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `AppToolExecutor+DoorUndo.swift` | Undo admission and replay |

extension AppToolExecutor {
    @concurrent private static func doorUndoLayout(root: URL) async -> JSONValue {
        SurfaceLayoutStore.read(dataRoot: root)
    }
    @concurrent private static func doorUndoRecipe(host: String?) async -> JSONValue {
        AgentRecipeStore.read(host: host)
    }
    @MainActor
    func doorUndo(input: [String: JSONValue], turn: Turn, execution: AppActionExecution) async throws -> JSONValue {
        let root = quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot()
        let session = turn.verifiedSessionID ?? input["__session_id"]?.scalarText ?? ""
        guard !session.isEmpty, let saved = await AgentWorkspaceNavigation.shared.undoReceipt(dataRoot: root, scope: session),
              case .object(let receipt) = saved, let action = receipt["action"]?.scalarText else {
            return Self.failure("nothing_to_undo", "This conversation has no readable retained change to undo. Nothing was written.",
                extra: ["remedy": Repair.terminal(instruction: """
                    No retained inverse is available. Do not invent an undo; inspect the affected state before choosing a new change.
                    """)])
        }
        if let reason = receipt["undo_unavailable"]?.scalarText {
            return Self.doorRefusal("undo_unavailable", reason, remedy: "inspect",
                "Read the recorded action's current contract; this receipt cannot undo it.", next: ["find": .string(action)])
        }
        let args: [String: JSONValue]
        switch action {
        case "layout.write":
            let outcome = await Self.doorUndoLayout(root: root)
            guard case .object(let read) = outcome, let previous = read["previous"] else {
                if !ChatToolOutcome.outputLooksSuccessful(outcome) { return outcome }
                return Self.failure("undo_unavailable", "The previous layout could not be read. Nothing was written.",
                    extra: ["remedy": .object(["kind": .string("inspect"),
                        "instruction": .string("Read the layout and its retained history; do not invent the previous layout."),
                        "next_call": .object(["tool": .string("app"), "input": .object(["action": .string("layout.read")])])])])
            }
            args = ["layout": previous, "layout_version": receipt["version"] ?? .null]
        case "agent.recipe_write":
            let outcome = await Self.doorUndoRecipe(host: receipt["host"]?.scalarText)
            guard case .object(let read) = outcome, let previous = read["previous"] else {
                if !ChatToolOutcome.outputLooksSuccessful(outcome) { return outcome }
                return Self.failure("undo_unavailable", "The previous recipe could not be read. Nothing was written.",
                    extra: ["remedy": .object(["kind": .string("inspect"),
                        "instruction": .string("Read this recipe and its retained history; do not invent the previous recipe."),
                        "next_call": .object(["tool": .string("app"), "input": .object(["action": .string("agent.recipe"),
                            "args": .object(["host": receipt["host"] ?? .null])])])])])
            }
            args = ["host": receipt["host"] ?? .null, "recipe": previous]
        case "setting.set":
            args = ["setting": receipt["setting"] ?? .null, "value": receipt["old_value"] ?? .null,
                    "because": receipt["user_request"] ?? .string("")]
        default:
            return Self.failure("undo_unavailable", "That receipt has no undo action. Nothing was written.",
                extra: ["remedy": Repair.terminal(instruction: "This receipt has no inverse. Inspect the affected state before choosing a new change.")])
        }
        guard let perform = execution.perform else {
            return Self.failure("door_unavailable", "Use app from a chat turn. Nothing was written.",
                extra: ["remedy": .object(["kind": .string("correct_arguments"),
                    "instruction": .string("Call app from inside a chat turn; this caller cannot bind a chat by supplying a session id."), "next_call": .null])])
        }
        return try await perform("app", ["action": .string(action), "args": .object(args),
                                         "__session_id": .string(session), "__undo_receipt": saved], turn, execution)
    }
}
