import Foundation
// Blueprint: | `CodexFinalReply.swift` | Read the final-message file as reply evidence |

/// The declared final-message file is the only reply source; process output is separate evidence.
enum CodexFinalReply {
    static func read(_ url: URL) -> (text: String?, failure: String?) {
        do {
            let text = try String(contentsOf: url, encoding: .utf8)
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return (nil, "Final-message file is empty: \(url.path)")
            }
            return (text, nil)
        } catch { return (nil, "\(url.path): \(error.localizedDescription)") }
    }
}
