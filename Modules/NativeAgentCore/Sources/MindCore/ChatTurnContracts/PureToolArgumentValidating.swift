import NativeAgentCore
import PersistenceCore
// Blueprint: | `PureToolArgumentValidating.swift` | Execution-parser preflight port without I/O |

public protocol PureToolArgumentValidating: Sendable {
    func argumentRefusal(tool: String, input: [String: JSONValue], turn: Turn) async -> JSONValue?
}
