import Foundation
import NativeAgentCore
// Blueprint: | `URLSessionResearchHTTPClient.swift` | Bounded research HTTP downloads and cancellation |


public final class URLSessionResearchHTTPClient: Sendable {
    public init() {}

    public func getBounded(
        url: URL, timeout: TimeInterval, maxBytes: Int, publicOrigin: Bool? = nil, resourceTimeout: TimeInterval? = nil
    ) async throws -> ResearchHTTPResponse {
        try Task.checkCancellation()
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = timeout
        request.setValue("NativeAgent/0.1", forHTTPHeaderField: "User-Agent")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = resourceTimeout ?? timeout
        let origin = if let publicOrigin { publicOrigin }
            else { try await BoundedResearchDownload.resolving { try BoundedResearchDownload.publicAddress(url) } }
        try Task.checkCancellation()
        let collector = BoundedResearchDownload(limit: max(0, maxBytes), publicOrigin: origin)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                collector.start(request: request, configuration: configuration, continuation: continuation)
            }
        } onCancel: {
            collector.cancel()
        }
    }
}
