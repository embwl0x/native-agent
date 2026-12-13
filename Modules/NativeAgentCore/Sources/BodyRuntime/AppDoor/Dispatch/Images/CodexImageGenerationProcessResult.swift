import Foundation
// Blueprint: | `CodexImageGenerationProcessResult.swift` | Codex process outcome and reply evidence |

struct CodexImageGenerationProcessResult: Sendable, Equatable {
    var exitCode: Int32
    var stdout: String
    var checkedStdout: String?
    var stderr: String
    var lastMessage: String
    var durationMs: Int
    var stopped: Bool = false
    var lastMessageFailure: String? = nil
}
