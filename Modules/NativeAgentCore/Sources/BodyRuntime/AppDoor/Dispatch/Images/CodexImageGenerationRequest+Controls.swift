import Foundation
import NativeAgentShared
// Blueprint: | `CodexImageGenerationRequest+Controls.swift` | Normalize supported Codex image controls |

extension CodexImageGenerationRequest {
    static let timeoutRange = 30...1800
    static let defaultTimeoutSeconds = 600

    func normalizedForBuiltIn() throws -> Self {
        var result = self
        let quality = TextNormalization.trimmedLowercasedOrEmpty(self.quality ?? "auto")
        guard ["medium", "low", "high", "auto"].contains(quality) else {
            throw ImageGenerationToolError.unsupportedControl("""
                Codex quality must be low, medium, high or auto; Flare/Sunburst, xhigh and max are not subscription selectors.
                """)
        }
        result.quality = quality
        let normalizedAction = TextNormalization.trimmedLowercasedOrEmpty(action)
        result.action = normalizedAction.isEmpty ? "auto" : normalizedAction
        guard ["auto", "generate", "edit"].contains(result.action),
              result.action != "edit" || !references.isEmpty else {
            throw ImageGenerationToolError.unsupportedControl("action must be auto, generate or edit; edit requires referenced_image_paths.")
        }
        result.timeoutSeconds = max(Self.timeoutRange.lowerBound, min(Self.timeoutRange.upperBound, timeoutSeconds))
        let requestedSize = size?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "auto"
        guard requestedSize.count <= 100 else {
            throw ImageGenerationToolError.unsupportedControl("Size/aspect preference is too long.")
        }
        result.size = requestedSize.isEmpty ? "auto" : requestedSize
        result.background = background.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard ["auto", "opaque", "transparent"].contains(result.background),
              result.background != "transparent" || result.outputFormat != "jpeg" else {
            throw ImageGenerationToolError.unsupportedControl("Background preference must be auto, opaque or transparent; transparency requires PNG/WebP.")
        }
        return result
    }
}
