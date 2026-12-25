import Foundation
import ProviderRouting
// Blueprint: | `ImageGenerationToolError.swift` | Typed image generation failures |

enum ImageGenerationToolError: Error, Equatable, Sendable, LocalizedError {
    case trustDenied
    case missingPrompt
    case unsupportedProvider(String)
    case codexUnavailable
    case codexFailed(exitCode: Int32, message: String)
    case noCodexImagesFound
    case notConfigured
    case authRejected
    case apiError(status: Int, message: String?)
    case transport(message: String)
    case invalidResponse(String)
    case invalidImageData
    case unsupportedControl(String)
    case routeCannotGenerateImages(route: String)

    var errorDescription: String? {
        switch self {
        case .trustDenied:
            return "[trust_denied] Image generation is disabled. In Trust, turn on ‘Allow image generation’, then try again."
        case .missingPrompt:
            return "prompt is required"
        case .unsupportedProvider(let provider):
            return """
                [image_generation_unsupported_provider] Work resolved to unsupported image backend '\(provider)'. Select an image-capable Work \
                route in Providers.
                """
        case .codexUnavailable:
            return "[image_generation_codex_unavailable] I need Codex CLI on this Mac to draw with your ChatGPT sign-in."
        case .codexFailed(let exitCode, let message):
            return "[image_generation_codex_failed] codex exec exited \(exitCode): \(message)"
        case .noCodexImagesFound:
            return "[image_generation_no_artifact] I couldn’t find a picture from Codex. Check whether your ChatGPT account can make images."
        case .notConfigured:
            return """
                [image_generation_openai_api_unavailable] OpenAI API images need a separately billed API key. In Providers, set up OpenAI and \
                save the key; select OpenAI for Work before calling image.generate.
                """
        case .authRejected:
            return """
                [image_generation_auth_error] OpenAI rejected the API key. On the Mac, open Providers → Accounts → \
                OpenAI API → Add key. Save the replacement in protected entry, then try again.
                """
        case .apiError(let status, let message):
            if let message, !message.isEmpty {
                return "[image_generation_api_error] HTTP \(status): \(message)"
            }
            return "[image_generation_api_error] HTTP \(status)"
        case .transport(let message):
            return "[image_generation_error] \(message)"
        case .invalidResponse(let message):
            return "[image_generation_invalid_response] \(message)"
        case .invalidImageData:
            return "[image_generation_invalid_image_data] Response did not include decodable base64 image data."
        case .unsupportedControl(let detail):
            return "[image_generation_unsupported_control] \(detail)"
        case .routeCannotGenerateImages(let route):
            let named = route.isEmpty
                ? "Work has no provider connected"
                : "Work runs on \(route), which generates no images"
            return "[image_generation_route_unavailable] \(named). Open Providers and give the "
                + "Work group a provider that makes images. NativeAgent will not send this to a "
                + "different one."
        }
    }
}
