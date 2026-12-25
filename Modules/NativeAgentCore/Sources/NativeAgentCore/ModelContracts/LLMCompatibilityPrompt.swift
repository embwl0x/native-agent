import Foundation
// Blueprint: | `LLMCompatibilityPrompt.swift` | `llmCompatibilityPrompt` |

package func completionPolicy(_ job: String, section: String = "prompt", arguments: [String] = []) throws -> String {
    let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/prompts/\(job).md")
    let text = try String(contentsOf: url, encoding: .utf8)
    let marker = "<!-- \(section) -->\n"
    let matches = text.components(separatedBy: "\n<!-- end -->\n").filter { $0.hasPrefix(marker) }
    guard matches.count == 1, let match = matches.first else {
        throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: url.path,
            NSLocalizedDescriptionKey: "Completion policy \(job).\(section) is missing or repeated."])
    }
    let template = String(match.dropFirst(marker.count))
    guard template.components(separatedBy: "%@").count - 1 == arguments.count,
          !template.replacingOccurrences(of: "%@", with: "").contains("%") else {
        throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: url.path,
            NSLocalizedDescriptionKey: "Completion policy \(job).\(section) has invalid substitutions."])
    }
    return String(format: template, locale: Locale(identifier: "en_US_POSIX"), arguments: arguments.map { $0 as CVarArg })
}

package func llmCompatibilityPrompt(
    messages: [LLMMessage],
    attachingImages: Bool = false,
    rolePrefix: (LLMMessage.Role) -> String
) -> (text: String, imageCount: Int) {
    var parts: [String] = []
    var imageCount = 0
    for m in messages {
        let prefix = rolePrefix(m.role)
        for block in m.content {
            switch block {
            case .text(let t):
                parts.append("\(prefix) \(t)")
            case .toolUse(_, let name, let inputJSON):
                let argsStr = String(data: inputJSON, encoding: .utf8) ?? "{}"
                parts.append("\(prefix) [tool_use \(name) \(argsStr)]")
            case .toolResult(_, let content, let failed):
                parts.append("\(prefix) " + EvidenceFrame.framed(failed ? "[tool_result, an error]" : "[tool_result]", content))
            case .image:
                imageCount += 1
                parts.append("\(prefix) " + (attachingImages ? "[Attached image #\(imageCount)]"
                    : "[Image #\(imageCount) was here; this route carries text only, so it is unseen.]"))
            case .reasoning: break
            }
        }
    }
    return (parts.joined(separator: "\n"), imageCount)
}
