import Foundation
import PersistenceCore
import NativeAgentCore
// Blueprint: | `AppDoorRoute.swift` | Held routing state for an admitted app call |

final class AppDoorRoute {
    var input: [String: JSONValue]
    let action: String
    let resolvedAction: AppActions.Resolution?
    let workspace: WorkspaceOperation
    let root: URL
    let scope: String
    let surface: String
    let inProcess: Bool
    let turn: Turn
    let execution: AppActionExecution
    init(input: [String: JSONValue], action: String, resolvedAction: AppActions.Resolution?,
         workspace: WorkspaceOperation, root: URL, scope: String, surface: String, inProcess: Bool, turn: Turn, execution: AppActionExecution) {
        self.input = input
        self.action = action
        self.resolvedAction = resolvedAction
        self.workspace = workspace
        self.root = root
        self.scope = scope
        self.surface = surface
        self.inProcess = inProcess
        self.turn = turn
        self.execution = execution
    }
}
