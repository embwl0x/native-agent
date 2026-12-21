import Foundation
import PersistenceCore
import NativeAgentCore
// Blueprint: | `DoorBoundCall.swift` | Held evidence from app action binding through settlement |

final class DoorBoundCall {
    let action: AppAction
    let schema: JSONValue
    let input: [String: JSONValue]
    let surface: String
    let inProcess: Bool
    let turn: Turn
    let execution: AppActionExecution
    let root: URL
    let ownsLever: Bool
    var receipt: [String: JSONValue]
    var args: [String: JSONValue] = [:]
    var read = false
    var ownerRemedy: JSONValue = .null
    var ownersOnly = false
    var call: [String: JSONValue] = [:]
    var scope = ""
    var returnsVersion = false
    init(resolved: AppActions.Resolution, input: [String: JSONValue], surface: String, inProcess: Bool, turn: Turn,
         execution: AppActionExecution, root: URL, ownsLever: Bool, receipt: [String: JSONValue]) {
        self.action = resolved.action
        self.schema = resolved.schema
        self.input = input
        self.surface = surface
        self.inProcess = inProcess
        self.turn = turn
        self.execution = execution
        self.root = root
        self.ownsLever = ownsLever
        self.receipt = receipt
    }
}
