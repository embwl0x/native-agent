// Blueprint: | `CodexImageGenerationRequest.swift` | Codex image-generation request and inputs |

struct CodexImageGenerationRequest: Sendable, Equatable {
    var prompt: String
    var size: String?
    var quality: String?
    var outputFormat: String
    var count: Int
    var timeoutSeconds: Int
    var action: String = "auto"
    var references: [CodexImageReference] = []
    var background: String = "auto"
}
