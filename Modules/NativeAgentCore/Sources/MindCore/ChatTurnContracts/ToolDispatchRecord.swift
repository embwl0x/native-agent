import NativeAgentCore
import PersistenceCore
// Blueprint: | `ToolDispatchRecord.swift` | Pre-execution call identity, result, intact model reading and bot check |

public struct ToolDispatchRecord: Sendable {
    public let id: String?
    public let name: String
    public let input: [String: JSONValue]
    public let ranCall: (tool: String, input: [String: JSONValue])
    public let result: JSONValue
    package let allowsReadBack: Bool
    package var wholeLook: String?
    package var lookHeld = false

    public init(
        id: String? = nil,
        name: String,
        input: [String: JSONValue],
        ranCall: (tool: String, input: [String: JSONValue]),
        result: JSONValue,
        allowsReadBack: Bool = false
    ) {
        self.id = id
        self.name = name
        self.input = input
        self.ranCall = ranCall
        self.result = result
        self.allowsReadBack = allowsReadBack
    }
}
