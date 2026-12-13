import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
// Blueprint: | `ActionContext.swift` | Admitted action context and dispatch ports |

struct ActionContext: Sendable {
    let client: ToolDispatcher
    var runtime: ActionRuntime { client.runtime }
    let turn: Turn
    let invocation: ChatToolInvocation
    let tool: String
    let surface: String
    let deskState: DeskState?
    let transportMetadata: [String: JSONValue]
}
