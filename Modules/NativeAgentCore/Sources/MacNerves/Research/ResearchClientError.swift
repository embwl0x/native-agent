import Foundation
// Blueprint: | `ResearchClientError.swift` | Research configuration, transport and response failures |

public enum ResearchClientError: LocalizedError, Sendable, Equatable {
    case notConfigured
    case malformedResponse(String)
    case httpStatus(Int)
    case transport(String)
    case noSuchHost(String, resolverFailure: String? = nil)
    case connectionRefused(String)
    case timedOut(String)
    case localServerNotRunning(String)

    public var failureReason: String? {
        switch self {
        case .noSuchHost: "no_such_host"
        case .connectionRefused: "connection_refused"
        case .timedOut: "timeout"
        case .transport: "transport_error"
        default: nil
        }
    }

    static func transportFailure(_ error: Error, url: URL) -> ResearchClientError {
        if let failure = error as? ResearchClientError { return failure }
        let host = url.host ?? url.absoluteString
        var cause = error as NSError
        for _ in 0..<5 {
            if cause.domain == NSURLErrorDomain {
                switch URLError.Code(rawValue: cause.code) {
                case .cannotFindHost, .dnsLookupFailed: return .noSuchHost(host)
                case .cannotConnectToHost: return .connectionRefused(host)
                case .timedOut: return .timedOut(host)
                default: break
                }
            }
            if cause.domain == NSPOSIXErrorDomain, cause.code == Int(POSIXErrorCode.ECONNREFUSED.rawValue) {
                return .connectionRefused(host)
            }
            guard let underlying = cause.userInfo[NSUnderlyingErrorKey] as? NSError else { break }
            cause = underlying
        }
        return .transport(String(describing: error))
    }

    /// Keep the source's actual failure visible instead of NSError's synthesized enum number.
    public var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "Web search is not configured. Open a known website in Browser, or set up a search connection."
        case .malformedResponse(let detail):
            return "The source could not be read: \(detail.prefix(400)). Check the address or open it in Browser."
        case .httpStatus(let status):
            return [404, 410].contains(status)
                ? "The page is not there (HTTP \(status))."
                : "The server answered with HTTP \(status)."
        case .noSuchHost(let host, let resolverFailure):
            return "No such host: \(host). DNS could not resolve the hostname; no page was read."
                + (resolverFailure.map { " \($0)." } ?? "")
        case .connectionRefused(let host):
            return "Connection refused by \(host); no page was read."
        case .timedOut(let host):
            return "The read from \(host) timed out; no page was read."
        case .transport(let detail) where detail.range(of: #"Code=-120[0-6]\b"#, options: .regularExpression) != nil:
            return "The site's security certificate is not valid for this address, so nothing was read. It may not be "
                + "the site it looks like; prefer the official domain."
        case .transport(let detail) where detail.contains("Code=-1022"):
            return "The site sent the read to an insecure http address, which this Mac refuses, so nothing was read. Try its https address."
        case .transport(let detail):
            return "The source could not be reached: \(detail.prefix(400))."
        case .localServerNotRunning:
            return "The configured local research service is not running. Start it or use another available research route."
        }
    }
}
