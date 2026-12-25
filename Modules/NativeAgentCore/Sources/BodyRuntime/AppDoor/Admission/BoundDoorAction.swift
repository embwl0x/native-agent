import NativeAgentCore
import PersistenceCore
// Blueprint: | `BoundDoorAction.swift` | Bound action evidence held on an invocation |

struct BoundDoorAction: ToolInvocationPart, Sendable {
    static let unset: BoundDoorAction? = nil
    let submitted: [String: JSONValue]
    let requested: String
    let actionID: String
    let tool: String
    let understood: [String]
    let plural: (String, [JSONValue])?
    let previewRead: AppAction?
}
