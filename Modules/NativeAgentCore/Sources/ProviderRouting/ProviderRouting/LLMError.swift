import Foundation
// Blueprint: | `LLMError.swift` | Provider routing, credential and stream failures |

public enum LLMError: Error, Equatable, LocalizedError {
    case failure(ProviderFailure)
    case notConfigured(provider: String)
    /// A fresh provider-owned catalog positively excludes an explicitly selected model. The selection is preserved for user repair; execution must not
    /// substitute a different model or provider.
    case modelUnavailable(provider: String, model: String)
    case authRejected(provider: String, detail: String?)
    case transient(message: String)
    case underlying(message: String)
    case invalidResponse(status: Int)
    case providerError(message: String)
    /// Missing terminal evidence is truncation, even for a request that permits a silent answer.
    case streamTruncated(message: String)
    /// Output-budget cuts preserve partial prose and withhold tools.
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
