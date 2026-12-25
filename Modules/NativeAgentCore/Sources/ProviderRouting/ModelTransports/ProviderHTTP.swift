import CoreFoundation
import Foundation
import NativeAgentCore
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
        let repair: ToolFailureError?
        switch (error as? URLError)?.code {
        case .secureConnectionFailed?, .serverCertificateUntrusted?, .serverCertificateHasBadDate?,
             .serverCertificateNotYetValid?, .serverCertificateHasUnknownRoot?:
            repair = ToolFailureError("I couldn’t connect securely. Check for a network sign-in or a VPN issue.",
                effects: .unknown, code: "provider_network_interrupted", recovery: .repair)
        default: repair = nil
        }
        return ProviderFailure.Diagnostic(
            cause: failure,
            detail: ProviderFailure.diagnosticDescription(error),
            deadlineExpired: nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorTimedOut,
            repair: repair, unreached: ProviderFailure.unreached(error)
        )
    }
    return ProviderFailure.normalize(fallback())
}

struct ProviderWait: Sendable {
    let seconds: Int
    let timing: ProviderFailure.Timing
    let spent: Bool

    init?(from response: URLResponse?, error: [String: Any]? = nil, now: Date = Date()) {
        let http = response as? HTTPURLResponse
        func remaining(_ epoch: Double) -> Int? {
            let left = (epoch - now.timeIntervalSince1970).rounded(.up)
            return left > 0 ? Int(exactly: left) : nil
        }
        func secondsValue(_ key: String) -> Double? {
            guard let value = error?[key] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() else { return nil }
            return value.doubleValue
        }
        let pause = http.flatMap { namedRetryAfter($0, now: now) }
        guard http == nil || http?.statusCode == 429 || pause != nil else { return nil }
        let header = http?.value(forHTTPHeaderField: "anthropic-ratelimit-unified-reset").flatMap { Double($0) }
        let relative = secondsValue("resets_in_seconds").map { now.timeIntervalSince1970 + $0 }
        let resets = [header, relative, secondsValue("resets_at")]
        let reset = http == nil || http?.statusCode == 429 ? resets.compactMap { $0 }.first { remaining($0) != nil } : nil
        let rejected = http?.value(forHTTPHeaderField: "anthropic-ratelimit-unified-status") == "rejected"
        spent = reset != nil && (rejected || error.map { ProviderFailure.Reason.planWindow(ProviderFailure.wireDetail($0)) } == true)
        if let reset, let left = remaining(reset), spent || pause == nil {
            timing = .reset(Date(timeIntervalSince1970: reset))
            seconds = max(left, pause ?? 0)
        } else if let pause {
            timing = .pause(now.addingTimeInterval(Double(pause)))
            seconds = pause
        } else { return nil }
    }
}

private func namedRetryAfter(_ http: HTTPURLResponse, now: Date) -> Int? {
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
