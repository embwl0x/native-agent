import Foundation
import NativeAgentCore
import DeskCore
// Blueprint: | `ImageGenerationAdmission.swift` | Image-generation policy admission and prompt bounds |

enum ImageGenerationAdmission {

    static func allowed(turn: Turn?, dataRoot: URL) async throws -> Bool {
        if turn?.imageGenerationFullMac == true { return true }
        return try SwiftNativeTrustCenter(dataRoot: dataRoot).savedPolicyFlag(
            block: "multimodalPolicy", key: "image_generation_openai", default: false)
    }

    static func clippedPrompt(_ prompt: String) -> String {
        let scalars = prompt.unicodeScalars
        guard scalars.count > 16_000 else { return prompt }
        return String(String.UnicodeScalarView(scalars.prefix(16_000)))
    }
}
