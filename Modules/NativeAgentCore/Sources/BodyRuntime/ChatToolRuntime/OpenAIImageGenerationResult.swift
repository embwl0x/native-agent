import Foundation
import PersistenceCore
// Blueprint: | `OpenAIImageGenerationResult.swift` | OpenAI image bytes and revised prompt |

struct OpenAIImageGenerationResult: Sendable, Equatable {
    struct Image: Sendable, Equatable {
        var index: Int
        var data: Data
        var revisedPrompt: String?
    }

    var model: String
    var images: [Image]
    var failures: [JSONValue]
    var usage: JSONValue?
}
