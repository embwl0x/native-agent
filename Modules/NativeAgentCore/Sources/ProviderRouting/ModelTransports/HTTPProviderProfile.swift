import Foundation
import NativeAgentCore
// Blueprint: | `HTTPProviderProfile.swift` | Provider HTTP profile and connection failure mapping |

protocol HTTPProviderProfile: ProviderTransportCapabilities {
    var providerId: String { get }
    var session: URLSession { get }
    var telemetry: LLMCallTraceRecorder { get }
    func requestOutputTokens(model: String, call: LLMCall) throws -> Int
    func connectionError(_ error: Error, request: URLRequest) -> LLMError
}

extension HTTPProviderProfile {
    func connectionError(_ error: Error, request: URLRequest) -> LLMError {
        transientNetworkError(error, provider: providerId, host: request.url?.host, operation: "streamMessages")
    }
}
