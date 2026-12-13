import Foundation
// Blueprint: | `LLMError.swift` | Provider routing, credential and stream failures |

public enum LLMError: Error, Equatable, LocalizedError {
    case failure(ProviderFailure)
    case notConfigured(provider: String)
    case modelUnavailable(provider: String, model: String)
    case authRejected(provider: String, detail: String?)
    case transient(message: String)
    case underlying(message: String)
    case invalidResponse(status: Int)
    case providerError(message: String)
    case streamTruncated(message: String)
    case outputLengthLimit(partial: String)

    public var errorDescription: String? {
        switch self {
        case .notConfigured: return "Connect your model in Settings to continue."
        case .modelUnavailable: return "The selected model is unavailable; choose another model."
        case .outputLengthLimit: return "The provider reached its output length limit."
        default: return ProviderFailure.classify(self)?.errorDescription
        }
    }
}
