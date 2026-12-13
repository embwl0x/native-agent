// Blueprint: | `OpenAIImageGenerationRequest.swift` | OpenAI image-generation request options |

struct OpenAIImageGenerationRequest: Sendable, Equatable {
    var prompt: String
    var model: String
    var size: String?
    var quality: String?
    var outputFormat: String
    var count: Int
}
