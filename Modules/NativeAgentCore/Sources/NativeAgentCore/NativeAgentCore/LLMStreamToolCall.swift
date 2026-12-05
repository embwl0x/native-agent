import Foundation
// Blueprint: | `LLMStreamToolCall.swift` | Streamed tool call shape |

/// Provider-issued tool call surfaced by a structured streaming adapter. `inputJSON` is the raw argument object bytes so ChatOrchestration can parse it with
/// the same JSONValue path used for non-streaming tool calls.
public struct LLMStreamToolCall: Sendable, Equatable {
    public let id: String
    public let name: String
    public let inputJSON: Data

    public init(id: String, name: String, inputJSON: Data) {
        self.id = id
        self.name = name
        self.inputJSON = inputJSON
    }
}
