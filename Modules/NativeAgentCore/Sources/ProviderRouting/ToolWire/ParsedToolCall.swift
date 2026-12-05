import PersistenceCore
// Blueprint: | `ParsedToolCall.swift` | Parsed text-wire call and invoke text |

package struct ParsedToolCall: Equatable {
    /// Provider-issued call id. Echoed back as `tool_result.tool_use_id` (Anthropic) or `function_call_output.call_id` (OpenAI). Empty when the text-marker
    /// protocol supplied none.
    package let id: String
    package let name: String
    package let input: [String: JSONValue]
    package var invokeRawText: [String: String] = [:]
    /// Text lane: undeclared fields or raw invoke content without parameters. Such a block is a result the agent wrote, not a call, and never runs.
    package var undeclaredKeys: [String] = []
    package var declarationFailure: JSONValue?
    package var repeatedKeys: [String] = []

    package init(
        id: String, name: String, input: [String: JSONValue],
        invokeRawText: [String: String] = [:]
    ) {
        self.id = id
        self.name = name
        self.input = input
        self.invokeRawText = invokeRawText
    }
}
