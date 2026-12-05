import Foundation
// Blueprint: | `UntrustedText.swift` | Neutralize action-like markup in room text |

public enum UntrustedText {
    public static func neutralized(_ text: String) -> String {
        text.replacingOccurrences(of: #"<(/?)(invoke|tool_use|tool_result|function_calls|function_results|parameter|antml:)"#,
                                  with: "‹$1$2", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"(?m)^([ \t]*)(NativeAgent tool result)"#, with: "$1│ $2",
                                  options: [.regularExpression, .caseInsensitive])
    }
}
