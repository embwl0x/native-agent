// Blueprint: | `ToolCallProtocolViolation.swift` | Text-wire protocol violation and refusal wording |

package struct ToolCallProtocolViolation: Equatable {
    enum Kind: String, Equatable {
        case markdownToolCallBlock
        case formattedToolUseMarker
        case malformedToolUseMarker
        case textOnlyCall
    }

    let kind: Kind
    var marker = ""

    package static let unreadCall = ToolCallProtocolViolation(kind: .malformedToolUseMarker, marker: "no complete call could be read from it")

    package var traceType: String { kind.rawValue }
    package var isTextOnlyCall: Bool { kind == .textOnlyCall }

    package var modelFeedback: String {
        if isTextOnlyCall {
            return "The reply contained only a call written as text. Use this conversation's executable call format."
        }
        if kind == .malformedToolUseMarker {
            return "Broken call text (\(marker)). This reply ran no calls. Use a JSON object in the conversation's call format. "
                + "When writing about calls, put the markup inside backticks."
        }
        return """
            The call was formatted as Markdown; no call from this reply ran. Use this conversation's executable call format.
            """
    }

}
