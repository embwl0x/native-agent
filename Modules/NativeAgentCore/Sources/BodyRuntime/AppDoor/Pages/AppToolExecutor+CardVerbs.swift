import SenseCore
import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
// Blueprint: | `AppToolExecutor+CardVerbs.swift` | Match bound app arguments to handler input and delegate to `PermissionLaw.personDecided` |

extension AppToolExecutor {
    public static func personDecided(tool: String, input: [String: JSONValue], turn: Turn) -> Bool {
        guard let act = turn.personAct, act.tool == "app", let id = act.input["action"]?.stringValue,
              let binding = AppActionBinding.declaredBinding(id), binding.tool == tool,
              case .object(let args) = act.input["args"] ?? .object([:]),
              binding.arguments(args) == input.filter({ !$0.key.hasPrefix("__") }) else { return false }
        return PermissionLaw.personDecided(tool: "app", input: ["action": .string(id), "args": .object(args)], turn: turn)
    }
}
