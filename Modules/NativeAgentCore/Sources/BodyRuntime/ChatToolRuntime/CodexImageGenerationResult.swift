import Foundation
import PersistenceCore
// Blueprint: | `CodexImageGenerationResult.swift` | Generated image files and Codex reply evidence |

struct CodexImageGenerationResult: Sendable, Equatable {
    var runId: String
    var model: String
    var sourceImages: [URL]
    var reply: String
    var stderr: String
    var exitCode: Int32
    var durationMs: Int
    var evidence: [JSONValue] = []
    var stopped: Bool = false
    var failures: [JSONValue] = []
}
