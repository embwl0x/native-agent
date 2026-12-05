import Foundation
// Blueprint: | `CodexImageGenerationInvocation.swift` | Codex image runner arguments and output paths |

struct CodexImageGenerationInvocation: Sendable, Equatable {
    var executable: String
    var arguments: [String]
    var cwd: URL
    var timeoutSeconds: Int
    var lastMessagePath: URL
    var environment: [String: String]
}
