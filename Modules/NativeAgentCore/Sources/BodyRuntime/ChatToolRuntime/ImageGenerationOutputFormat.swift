import Foundation
// Blueprint: | `ImageGenerationOutputFormat.swift` | Resolve image output formats |

/// Dispatch and request normalization share this check; only omission defaults.
enum ImageGenerationOutputFormat {
    static func decode(_ raw: String?) throws -> String {
        guard let raw else { return "png" }
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "png": return "png"
        case "jpg", "jpeg": return "jpeg"
        case "webp": return "webp"
        default: throw ImageGenerationToolError.unsupportedControl("output_format must be png, jpeg or webp.")
        }
    }
}
