import NativeAgentCore
import PersistenceCore
// Blueprint: | `ToolDispatchRecord.swift` | `ToolDispatchRecord`; Pre-execution call identity |

public struct ToolDispatchRecord: Sendable {
    public let id: String?
    public let name: String
    public let input: [String: JSONValue]
    public let ranCall: (tool: String, input: [String: JSONValue])
    public let result: JSONValue

    public init(
        id: String? = nil,
        name: String,
        input: [String: JSONValue],
        ranCall: (tool: String, input: [String: JSONValue]),
        result: JSONValue
    ) {
        self.id = id
        self.name = name
        self.input = input
        self.ranCall = ranCall
        self.result = result
    }
}
