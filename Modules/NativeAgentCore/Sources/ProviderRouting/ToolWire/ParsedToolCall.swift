import PersistenceCore
// Blueprint: | `ParsedToolCall.swift` | Parsed text-wire call and invoke text |

package struct ParsedToolCall: Equatable {
    package let id: String
    package let name: String
    package let input: [String: JSONValue]
    package var invokeRawText: [String: String] = [:]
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
