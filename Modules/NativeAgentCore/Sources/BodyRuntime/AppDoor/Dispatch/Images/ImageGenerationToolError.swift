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
            return """
                [image_generation_codex_unavailable] Codex image generation is unavailable. It requires the Codex command-line tool installed on \
                this Mac and signed in with an account that can use Codex image generation. Install the Codex command-line tool if needed, then \
                run `codex login` in Terminal. Signing in to ChatGPT chat in NativeAgent alone does not complete this setup.
                """
        case .codexFailed(let exitCode, let message):
            return "[image_generation_codex_failed] codex exec exited \(exitCode): \(message)"
        case .noCodexImagesFound:
            return """
                [image_generation_no_artifact] Codex returned no collectable image. Check image-generation access in the installed Codex \
                CLI/account. To choose the separately billed OpenAI API instead, open Providers, set up OpenAI with an API key, then select \
                OpenAI for Work before calling image.generate.
                """
        case .notConfigured:
            return """
                [image_generation_openai_api_unavailable] OpenAI API images need a separately billed API key. In Providers, set up OpenAI and \
                save the key; select OpenAI for Work before calling image.generate.
                """
        case .authRejected:
            return """
                [image_generation_auth_error] OpenAI rejected the API key. On the Mac, open Providers → Accounts or Add a provider → \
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
