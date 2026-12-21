import Foundation
// Blueprint: | `ProviderHTTP.swift` | Shared provider sessions, request headers, transport errors and retry timing |

public enum ProviderHTTP {
    public static let session: URLSession = makeSession()

    public static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = .infinity
        config.timeoutIntervalForResource = .infinity
        config.waitsForConnectivity = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        return URLSession(configuration: config)
    }
}

func applyStreamingLLMHeaders(to request: inout URLRequest) {
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
    request.setValue("NativeAgent (Darwin)", forHTTPHeaderField: "User-Agent")
}

func mapTransportError(_ error: Error, fallback: @autoclosure () -> LLMError) -> Error {
    if error is CancellationError { return CancellationError() }
    let nsError = error as NSError
    if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled, Task.isCancelled {
        return CancellationError()
    }
    if error is any ProviderFailureWrapping { return error }
    if let failure = ProviderFailure.classify(error) {
        return ProviderFailure.Diagnostic(
            cause: failure,
            detail: ProviderFailure.diagnosticDescription(error),
            deadlineExpired: nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorTimedOut,
            unreached: ProviderFailure.unreached(error)
        )
    }
    return ProviderFailure.normalize(fallback())
}

func throwIfChatCompletionsError(
    status: Int,
    data: Data,
    response: URLResponse? = nil
) throws {
    guard !(200..<300).contains(status) else { return }
    let detail = ProviderFailure.wireDetail(data)
    let retryAfter = parseRetryAfterSeconds(from: response)
    throw ProviderFailure.Diagnostic(cause: .http(
        status: status,
        detail: detail,
        retryAfter: retryAfter
    ), detail: "HTTP \(status): \(detail)", retryAfter: retryAfter)
}

func parseRetryAfterSeconds(from response: URLResponse?, now: Date = Date()) -> Int? {
    guard let http = response as? HTTPURLResponse else { return nil }
    guard
        let raw = http.value(forHTTPHeaderField: "Retry-After")?
            .trimmingCharacters(in: .whitespacesAndNewlines),
        !raw.isEmpty
    else { return nil }
    if let secs = Int(raw) { return secs >= 0 ? secs : nil }
    let fmt = DateFormatter()
    fmt.locale = Locale(identifier: "en_US_POSIX")
    fmt.timeZone = TimeZone(identifier: "GMT")
    fmt.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
    if let date = fmt.date(from: raw) {
        let delta = date.timeIntervalSince(now).rounded(.up)
        guard delta.isFinite, delta < Double(Int.max) else { return nil }
        if delta <= 0 { return 0 }
        return Int(delta)
    }
    return nil
}

func transientNetworkError(_ error: Error, provider: String, host: String?, operation: String) -> LLMError {
    let location = host.map { " for \($0)" } ?? ""
    let detail = ProviderFailure.diagnosticDescription(error).prefix(400)
    return .transient(message: "\(provider) \(operation) failed\(location): \(detail)")
}
