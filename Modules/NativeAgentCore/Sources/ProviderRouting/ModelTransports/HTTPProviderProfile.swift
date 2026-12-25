import Foundation
import NativeAgentCore
// Blueprint: | `HTTPProviderProfile.swift` | Provider HTTP profile, the form its requests are sent in, the bodyless and unsigned call that opens its connection before a request, and connection failure mapping |

protocol HTTPProviderProfile: ProviderTransportCapabilities {
    var providerId: String { get }
    var session: URLSession { get }
    var address: URL? { get }
    var telemetry: LLMCallTraceRecorder { get }
    func requestOutputTokens(model: String, call: LLMCall) throws -> Int
    func connectionError(_ error: Error, request: URLRequest) -> LLMError
    func outgoing(_ request: URLRequest) throws -> URLRequest
}

extension HTTPProviderProfile {
    func connectionError(_ error: Error, request: URLRequest) -> LLMError {
        transientNetworkError(error, provider: providerId, host: request.url?.host, operation: "streamMessages")
    }

    func outgoing(_ request: URLRequest) throws -> URLRequest { request }

    func connect() async {
        guard let address else { return }
        var request = URLRequest(url: address)
        request.httpMethod = "HEAD"
        request.httpShouldHandleCookies = false
        request.setValue("NativeAgent (Darwin)", forHTTPHeaderField: "User-Agent")
        await OpenedConnections.open(address) { [request] in (try? await session.data(for: request)) != nil }
    }
}
