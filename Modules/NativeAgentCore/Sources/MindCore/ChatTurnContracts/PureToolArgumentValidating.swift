import NativeAgentCore
import PersistenceCore
// Blueprint: | `PureToolArgumentValidating.swift` | Execution-parser preflight port without I/O |

/// Use the execution parser without I/O or permission requests so preflight and execution return the same actionable error.
public protocol PureToolArgumentValidating: Sendable {
    func argumentRefusal(tool: String, input: [String: JSONValue], turn: Turn) async -> JSONValue?
}
