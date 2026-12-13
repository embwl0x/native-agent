// Blueprint: | `StructuredChatExecution.swift` | Pair a chat response with its typed execution outcome |

package struct StructuredChatExecution: Sendable {
    package var response: ChatResponse
    let turn: Result<TurnEngineResult, any Error>

    func responseOrThrow() throws -> ChatResponse {
        _ = try turn.get()
        return response
    }
}
