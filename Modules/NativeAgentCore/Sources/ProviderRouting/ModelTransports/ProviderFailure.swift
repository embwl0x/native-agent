import SenseCore
import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ProviderFailure.swift` | Typed provider diagnostics, failure classification and work evidence |

public enum ProviderFailure: Error, Equatable, Sendable, LocalizedError, Codable {
    case authExpired
    case codexCLISessionExpired
    case rateLimited(retryAfter: Int?, reason: Reason? = nil, timing: Timing? = nil)
    case quotaExceeded(retryAfter: Int?, reason: Reason? = nil, timing: Timing? = nil)
    case billingNotConfigured
    case overloaded
    case contextTooLong
    case network
    case offline
    case noReply(provider: String, seconds: Int, events: Int, account: String)
    case outputLimit
    case refused
    case requestRejected(reason: Reason? = nil)
    case malformedResponse
    case emptyCompletion
    case routingUnavailable
    case modelUnavailable
    case noModel

    public var errorDescription: String? {
        switch self {
        case .authExpired: return "Your model connection needs attention; reconnect it in Providers."
        case .codexCLISessionExpired: return "Your Codex CLI sign-in needs updating. Run codex once, or sign in in NativeAgent."
        case .rateLimited, .quotaExceeded:
            let why = (reportedReason ?? .unknown).line("The provider")
            return why + (timing.map { " " + $0.line } ?? "")
        case .requestRejected(let reason?): return reason.line("The provider")
        case .billingNotConfigured: return "Billing is not set up for this account. Set it up at the provider before another request."
        case .overloaded: return "The model is busy; try again in a moment."
        case .contextTooLong: return "I couldn’t fit this request in the model. Send less at once or choose a model that can read more."
        case .network: return "I lost the connection. Check this Mac’s network and try again."
        case .offline: return "This Mac is offline. Check what came through before trying again."
        case .noReply(_, _, _, let account):
            return account
        case .outputLimit: return "The model reached its output limit. Keep any partial output and request only the missing portion."
        case .refused: return "The model refused this request. Read the refusal and stop if it is disallowed."
        case .requestRejected(nil): return "The provider declined my request. Try a different model in Providers."
        case .malformedResponse: return "The model returned an unreadable response; try again."
        case .emptyCompletion: return "The model finished its reply without words or a step, so nothing in that reply was said or done."
        case .routingUnavailable: return "Your model settings could not be loaded; check your model connection in Providers."
        case .modelUnavailable: return "The selected model is unavailable; choose another model."
        case .noModel: return "There is nothing to think with yet. Sign in and choose a Chat model in Providers."
        }
    }

    static func checkNetworkAccess(_ response: HTTPURLResponse) throws {
        let status = response.statusCode
        let message: String
        switch status {
        case 511: message = "Sign in to this Mac’s network in a browser."
        case 407: message = "This network needs a sign-in. Check Network in System Settings."
        case 200..<300 where response.mimeType?.lowercased() == "text/html":
            message = "I got a web page. Check your browser for a network sign-in."
        default: return
        }
        let remote = status == 511 || status == 407 || ProviderWire.requiresNetworkPath(response.url)
        let repair = ToolFailureError(remote ? message : "I got a web page. Check the local server address in Providers.",
            effects: .unknown, code: remote ? "provider_network_interrupted" : "provider_response_invalid", recovery: .repair)
        throw Diagnostic(cause: remote ? .network : .malformedResponse, detail: "HTTP \(status): \(repair.message)",
                         repair: repair, retryAfter: ProviderWait(from: response)?.seconds)
    }

    public static func http(status: Int, detail: String = "", retryAfter: Int? = nil, provider: String = "",
                            error: [String: Any]? = nil, timing: Timing? = nil, spent: Bool = false) -> Self {
        var reason = Reason.reported(provider: provider, status: status, error: error, detail: detail)
        if spent, reason == nil || reason == .traffic { reason = .window }
        return httpCause(status: status, detail: detail, retryAfter: retryAfter).explained(by: reason, timing: timing)
    }

    private static func httpCause(status: Int, detail: String, retryAfter: Int?) -> Self {
        if billingNotConfigured(detail) { return .billingNotConfigured }
        switch status {
        case 401: return detail.lowercased().contains("is not authorized to perform") ? .requestRejected() : .authExpired
        case 402: return .quotaExceeded(retryAfter: retryAfter)
        case 429: return quotaExceeded(detail) ? .quotaExceeded(retryAfter: retryAfter) : .rateLimited(retryAfter: retryAfter)
        case 413: return .contextTooLong
        case 407, 408, 511: return .network
        case 409, 425, 500...599: return .overloaded
        case 200..<300, 0: return .malformedResponse
        default:
            if contextOverflow(detail) { return .contextTooLong }
            if quotaExceeded(detail) { return .quotaExceeded(retryAfter: retryAfter) }
            if rateLimitWording(detail) { return .rateLimited(retryAfter: retryAfter) }
            if modelUnavailable(detail) { return .modelUnavailable }
            if modelRefusal(detail) { return .refused }
            if authenticationRejected(detail) { return .authExpired }
            return .requestRejected()
        }
    }

    static func wireDetail(_ object: [String: Any]) -> String {
        ["type", "code", "error_code", "message", "error"].compactMap { object[$0] as? String }.joined(separator: " ")
    }

    static func errorObject(_ data: Data) -> [String: Any]? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object["error"] as? [String: Any] ?? object
    }

    static func wireDetail(_ data: Data) -> String {
        guard let object = errorObject(data) else {
            return String(decoding: data.prefix(4096), as: UTF8.self)
        }
        return wireDetail(object)
    }

    public static func wire(_ detail: String, fallback: Self = .requestRejected()) -> Self {
        let reason = Reason.reported(provider: "", status: nil, error: nil, detail: detail)
        return wireCause(detail.lowercased(), fallback: fallback).explained(by: reason)
    }

    private static func wireCause(_ text: String, fallback: Self) -> Self {
        if billingNotConfigured(text) { return .billingNotConfigured }
        if contextOverflow(text) { return .contextTooLong }
        if let status = Self.httpStatusCode(inDescription: text), status >= 400 {
            return httpCause(status: status, detail: text, retryAfter: nil)
        }
        if authenticationRejected(text) {
            return .authExpired
        }
        if quotaExceeded(text) { return .quotaExceeded(retryAfter: nil) }
        if rateLimitWording(text) { return .rateLimited(retryAfter: nil) }
        if modelUnavailable(text) { return .modelUnavailable }
        if ["overloaded", "unavailable", "server_error", "try again later", "api_error",
            "internal server error", "internal_server_error", "bad gateway", "gateway timeout"].contains(where: text.contains) {
            return .overloaded
        }
        if ["llm: transient", "connection refused", "cannot connect", "network connection was lost", "code=-1001", "timed out", "upstream connect",
            "disconnect/reset", "transport failure"].contains(where: text.contains) {
            return .network
        }
        if text.contains("stop_reason=max_tokens") { return .outputLimit }
        if modelRefusal(text) { return .refused }
        return fallback
    }

    private static func authenticationRejected(_ detail: String) -> Bool {
        let text = detail.lowercased()
        return ["invalid_api_key", "invalid authentication", "authentication_error", "unauthorized", "token expired", "expired token", "invalid token",
                "unrecognizedclientexception"]
            .contains(where: text.contains)
    }

    private static func modelRefusal(_ detail: String) -> Bool {
        let text = detail.lowercased()
        return text == "refusal" || text.hasPrefix("refusal ")
            || ["stop_reason=refusal", "content_filter", "content_policy_violation"].contains(where: text.contains)
    }

    private static func billingNotConfigured(_ detail: String) -> Bool {
        detail.lowercased().contains("billing_not_configured")
    }

    private static func quotaExceeded(_ detail: String) -> Bool {
        let text = detail.lowercased()
        return Reason.planWindow(text) || ["usage exhausted", "usage is exhausted", "out of extra usage", "quota exceeded", "insufficient_quota",
            "usage limit", "credit balance", "billing limit", "quota_exceeded", "spending limit", "billing_error", "payment_required"]
            .contains(where: text.contains)
    }

    static let ratePhrases = ["rate limit", "rate_limit", "too many requests"]

    static func rateLimitWording(_ detail: String) -> Bool {
        ratePhrases.contains(where: detail.lowercased().contains)
    }

    private static func modelUnavailable(_ detail: String) -> Bool {
        let text = detail.lowercased()
        return ["model_not_found", "model_not_available", "model not found", "model not available", "model unavailable", "model is unavailable",
            "does not exist or you do not have access", "claude_code_version_too_old", "does not support this model", "or newer is required"].contains(
                where: text.contains)
    }

    private static func contextOverflow(_ detail: String) -> Bool {
        let text = detail.lowercased()
        return ["prompt is too long", "context_length_exceeded", "context length", "exceeds the context window", "input is too long", "input too long",
            "too many total text bytes", "request_too_large", "exceeds the model's maximum", "max_tokens exceed"].contains(where: text.contains)
    }

    static func codexHTTPFailure(status: Int, textFailure: @autoclosure () -> LLMError) -> Self {
        let failure: Self = status == 403 ? .authExpired : http(status: status)
        guard status == 429 || ProviderRecoveryPolicy.unanswered(failure), let prior = classify(textFailure()) else { return failure }
        return ProviderRecoveryPolicy.unanswered(prior) ? failure : prior
    }

    static func httpStatusCode(inDescription description: String) -> Int? {
        let haystack = description.lowercased()
        let prefix = String(haystack[haystack.startIndex..<(haystack.firstIndex(of: "{") ?? haystack.endIndex)])
        let reasons = "request timeout|conflict|gone|payload too large|"
            + "request entity too large|content too large|unprocessable entity|"
            + "precondition failed|too early|too many requests|"
            + "internal server error|not implemented|bad gateway|"
            + "service unavailable|gateway timeout"
        let patterns: [(pattern: String, subject: String)] = [
            (#"http[/ ][0-9.]*\s*([1-5][0-9]{2})(?![0-9])"#, haystack),
            (#"status[ _-]?code[^0-9a-z]{0,3}([1-5][0-9]{2})(?![0-9])"#, haystack),
            (#"(?<!["'])\bstatus[ :][ :]?\s*([1-5][0-9]{2})(?![0-9])"#, prefix),
            (#"\b([1-5][0-9]{2})\s+(?:\#(reasons))\b"#, haystack),
        ]
        for (pattern, subject) in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let full = NSRange(subject.startIndex..<subject.endIndex, in: subject)
            guard let match = regex.firstMatch(in: subject, range: full),
                  match.numberOfRanges > 1,
                  let range = Range(match.range(at: 1), in: subject),
                  let code = Int(subject[range])
            else { continue }
            return code
        }
        return nil
    }

    static func isRecoverableStatus(_ status: Int) -> Bool {
        switch status {
        case 408, 409, 425, 429:
            return true
        default:
            return (500...599).contains(status)
        }
    }

    public static func classify(_ error: Error) -> Self? {
        if error is CancellationError { return nil }
        if let failure = error as? Self { return failure }
        if error is ProviderRoutingError { return .routingUnavailable }
        if let wrapped = error as? any ProviderFailureWrapping { return classify(wrapped.providerFailureCause) }
        if let error = error as? LLMError {
            switch error {
            case .failure(let failure): return failure
            case .notConfigured: return .routingUnavailable
            case .authRejected(_, let detail): return wire(detail ?? "", fallback: .authExpired)
            case .modelUnavailable: return .modelUnavailable
            case .outputLengthLimit: return .outputLimit
            case .invalidResponse(let status): return http(status: status)
            case .transient(let detail): return wire(detail, fallback: .network)
            case .streamTruncated: return .network
            case .providerError(let detail): return wire(detail)
            case .underlying(let detail): return wire(detail, fallback: .malformedResponse)
            }
        }
        if error is URLError { return .network }
        return nil
    }

    static func normalize(_ error: Error, admitted: Bool = false) -> Error {
        if error is CancellationError || ((error as? URLError)?.code == .cancelled && Task.isCancelled) { return CancellationError() }
        if admitted, let diagnostic = error as? Diagnostic {
            return Diagnostic(cause: diagnostic.cause, detail: diagnostic.detail,
                              deadlineExpired: diagnostic.deadlineExpired, admitted: true,
                              repair: diagnostic.repair, tries: diagnostic.tries, retryAfter: diagnostic.retryAfter,
                              unreached: diagnostic.unreached)
        }
        if error is any ProviderFailureWrapping { return error }
        if let error = error as? LLMError {
            switch error {
            case .outputLengthLimit, .modelUnavailable, .notConfigured: return error
            default: break
            }
        }
        let nsError = error as NSError
        return Diagnostic(cause: classify(error) ?? .malformedResponse,
                          detail: diagnosticDescription(error),
                          deadlineExpired: nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorTimedOut,
                          admitted: admitted, unreached: unreached(error))
    }

    static func retryDelay(after error: Error) -> Int? {
        if let diagnostic = error as? Diagnostic, let seconds = diagnostic.retryAfter { return seconds }
        if let failure = error as? ProviderFailure {
            switch failure {
            case .rateLimited(let seconds, _, _), .quotaExceeded(let seconds, _, _): return seconds
            default: return nil
            }
        }
        if case .failure(let failure)? = error as? LLMError { return retryDelay(after: failure) }
        return (error as? any ProviderFailureWrapping).flatMap { retryDelay(after: $0.providerFailureCause) }
    }

    static func unreached(_ error: Error) -> Bool {
        if let diagnostic = error as? Diagnostic { return diagnostic.unreached }
        let error = error as NSError
        return error.domain == NSURLErrorDomain && [NSURLErrorNotConnectedToInternet, NSURLErrorCannotFindHost,
            NSURLErrorCannotConnectToHost, NSURLErrorDNSLookupFailed].contains(error.code)
    }

    public struct Diagnostic: Error, LocalizedError, Sendable, ProviderFailureWrapping {
        public let cause: ProviderFailure
        public let detail: String
        public let deadlineExpired: Bool
        public let admitted: Bool
        public let repair: ToolFailureError?
        public let tries: Int
        public let retryAfter: Int?
        public let unreached: Bool
        public init(cause: ProviderFailure, detail: String, deadlineExpired: Bool = false, admitted: Bool = false,
                    repair: ToolFailureError? = nil, tries: Int = 1, retryAfter: Int? = nil, unreached: Bool = false) {
            self.unreached = unreached
            self.cause = cause
            self.detail = String(ContextSecretContentPolicy.redactedFragment(detail).prefix(4096))
            self.deadlineExpired = deadlineExpired
            self.admitted = admitted
            self.repair = repair
            self.tries = tries
            self.retryAfter = retryAfter
        }
        public var errorDescription: String? { repair?.message ?? cause.errorDescription }
        public var providerFailureCause: Error { cause }
    }

    public static func diagnosticDescription(_ error: Error) -> String {
        if let error = error as? Diagnostic { return error.detail }
        if let wrapper = error as? any ProviderFailureWrapping {
            return diagnosticDescription(wrapper.providerFailureCause)
        }
        let detail: String
        if let error = error as? LLMError {
            switch error {
            case .transient(let message), .underlying(let message),
                 .providerError(let message), .streamTruncated(let message): detail = message
            case .invalidResponse(let status): detail = "HTTP \(status)"
            case .authRejected(let provider, let message): detail = "\(provider): \(message ?? "authentication rejected")"
            case .outputLengthLimit(let partial): detail = "output length limit after \(partial.utf8.count) bytes"
            default: detail = String(describing: error)
            }
        } else {
            let ns = error as NSError
            detail = "\(ns.domain) code=\(ns.code): \(ns.localizedDescription)"
        }
        return String(ContextSecretContentPolicy.redactedFragment(detail).prefix(4096))
    }

    public static func repair(_ error: Error, provider: String, model: String, surface: String) -> ToolFailureError {
        if let carried = (error as? Diagnostic)?.repair { return carried }
        if error is CancellationError || (error as? URLError)?.code == .cancelled {
            return ToolFailureError("""
                provider_call_cancelled: The model call was cancelled. Keep any output already received and leave the call stopped; no further action is \
                needed.
                """,
                effects: .unknown, code: "provider_call_cancelled", status: .cancelled,
                instruction: "Keep any output already received and leave the call stopped; no further action is needed.", recovery: .terminal)
        }
        let group = "providers." + (ProviderSurfaceGroups.group(for: surface) ?? ProviderSurfaceGroups.chat).id
        let detail = diagnosticDescription(error)
        let cause = classify(error)
        let failure: ToolFailureError
        if let thrown = error as? ToolFailureError { failure = thrown }
        else if let routing = error as? ProviderRoutingError { failure = routing.repair }
        else if case .outputLengthLimit(let partial) = error as? LLMError {
            let instruction = "Keep any partial output and request only the missing portion; inspect model choices with setting.get \(group)_model."
            return ToolFailureError(
                "provider_output_limit: \(provider) · \(model) reached its output limit (\(detail)). \(instruction)",
                effects: partial.isEmpty ? .none : .partial,
                nextCall: ToolFailureError.call("app", ["action": .string("setting.get"), "args": .object(["setting": .string(group + "_model")])]),
                code: "provider_output_limit", instruction: instruction, recovery: .inspect)
        }
        else {
            switch cause {
            case .authExpired?, .codexCLISessionExpired?:
                let connection = ProviderRouter.displayName(for: provider)
                let signIn = NativeOAuthFlow.signInControl(providerID: provider)
                let owner = connection + " (" + provider + ") saved " + (signIn == nil ? "API key" : "sign-in")
                let tap = signIn ?? "Providers → Accounts → \(ProviderInfo.shownName(provider, runtime: connection)) → Add key → protected entry on the Mac"
                let instruction = "Ask the user to reconnect at \(tap)."
                failure = ToolFailureError("provider_auth_expired: \(owner): \(detail). \(instruction)", effects: .none, owner: owner, tap: tap,
                    code: "provider_auth_expired", instruction: instruction, recovery: .repair)
            case .routingUnavailable?, .modelUnavailable?:
                let setting = group + (cause == .modelUnavailable ? "_model" : "_account")
                let code = cause == .modelUnavailable ? "provider_model_unavailable" : "provider_routing_unavailable"
                let instruction = "Read setting.get \(setting), then use setting.set with a listed value for \(surface)."
                failure = ToolFailureError(
                    "\(code): \(provider) · \(model): \(detail). \(instruction)",
                    effects: .none, owner: "setting " + setting,
                    nextCall: ToolFailureError.call("app", ["action": .string("setting.get"), "args": .object(["setting": .string(setting)])]),
                    code: code, instruction: instruction, recovery: .repair)
            case .noModel?:
                let instruction = Self.noModel.localizedDescription
                return ToolFailureError("provider_no_model: \(instruction)", effects: .none, tap: "Providers → Accounts",
                    code: "provider_no_model", instruction: instruction, recovery: .repair)
            case .contextTooLong?:
                let instruction = "Inspect the retained input and model window; reduce the input or repair its size measurement before continuing."
                return ToolFailureError(
                    "provider_context_limit: \(provider) · \(model): the context is full (\(detail)). \(instruction)",
                    effects: .none,
                    code: "provider_context_limit", instruction: instruction, recovery: .repair)
            default:
                let code: String
                let instruction: String
                let status: ToolFailureError.Status
                switch cause {
                case .refused?: status = .refused
                case .noReply?: status = .timeout
                default: status = (error as? Diagnostic)?.deadlineExpired == true ? .timeout : .failed
                }
                switch cause {
                case .rateLimited?, .quotaExceeded?, .requestRejected(_?)?:
                    switch cause {
                    case .rateLimited?: code = "provider_rate_limited"
                    case .quotaExceeded?: code = "provider_quota_exceeded"
                    default: code = "provider_request_rejected"
                    }
                    let reason = cause?.reportedReason ?? .unknown
                    instruction = "\(reason.brief). Check setting.get \(group)_model."
                case .billingNotConfigured?:
                    code = "provider_billing_not_configured"
                    instruction = Self.billingNotConfigured.localizedDescription
                case .outputLimit?:
                    code = "provider_output_limit"
                    instruction = "Keep any partial output and request only the missing portion; inspect model choices with setting.get \(group)_model."
                case .refused?:
                    code = "provider_refused"
                    instruction = "Read the refusal and stop if the request is disallowed; otherwise address the reported concern."
                case .requestRejected?:
                    code = "provider_request_rejected"
                    instruction = "Inspect the rejection and correct the reported request error before another request."
                case .network?:
                    code = "provider_network_interrupted"
                    instruction = "Check this Mac's internet connection in System Settings → Network; preserve any output already received."
                case .offline?:
                    code = "provider_offline"
                    instruction = "Wait for this Mac's network to return before another request."
                case .noReply?:
                    code = "provider_no_reply"
                    instruction = """
                        Inspect the deadline evidence and preserve any output already received; inspect the selected model with setting.get \
                        \(group)_model.
                        """
                case .overloaded?:
                    code = "provider_overloaded"
                    instruction = "Wait for provider capacity before another request; inspect model choices with setting.get \(group)_model."
                case .emptyCompletion?:
                    code = "provider_empty_completion"
                    instruction = """
                        Nothing in that reply ran; keep what this turn already did and inspect the selected model with setting.get \
                        \(group)_model before relying on another request.
                        """
                default:
                    code = "provider_response_invalid"
                    instruction = """
                        Preserve any output already received and inspect the response error before continuing; inspect the selected model with \
                        setting.get \(group)_model.
                        """
                }
                return ToolFailureError(
                    "\(code): \(provider) · \(model) response stopped: \(detail). \(instruction)",
                    effects: .unknown,
                    nextCall: cause == .network || cause == .offline ? nil : ToolFailureError.call("app", ["action": .string("setting.get"), "args":
                        .object(["setting": .string(group + "_model")])]),
                    tap: cause == .network || cause == .offline ? "System Settings → Network" : nil,
                    code: code, status: status,
                    instruction: instruction, recovery: .inspect)
            }
        }
        return failure
    }

    public var encoded: String? { (try? JSONEncoder().encode(self)).map { String(decoding: $0, as: UTF8.self) } }

    public static func decoded(_ encoded: String) -> Self? {
        try? JSONDecoder().decode(Self.self, from: Data(encoded.utf8))
    }

    static func wireError(_ object: [String: Any], provider: String, detail description: String? = nil) -> Diagnostic {
        let fields = wireDetail(object)
        let detail = description ?? fields
        let evidence = description.map { fields + " " + $0 } ?? fields
        let status = ["code", "error_code"].compactMap { key -> Int? in
            object[key] as? Int ?? (object[key] as? String).flatMap(Int.init)
        }.first { (400...599).contains($0) }
        let reason = Reason.reported(provider: provider, status: status, error: object, detail: evidence)
        let failure = status.map { httpCause(status: $0, detail: evidence, retryAfter: nil) }
            ?? wireCause(evidence.lowercased(), fallback: .requestRejected())
        switch failure {
        case .rateLimited, .quotaExceeded:
            let wait = ProviderWait(from: nil, error: object)
            return Diagnostic(cause: failure.explained(by: reason, timing: wait?.timing), detail: detail, retryAfter: wait?.seconds)
        default: return Diagnostic(cause: failure.explained(by: reason), detail: detail)
        }
    }
}

public protocol ProviderFailureWrapping: Error {
    var providerFailureCause: Error { get }
    var providerWorkState: ProviderFailure.WorkState? { get }
}

extension ProviderFailureWrapping {
    public var providerWorkState: ProviderFailure.WorkState? { nil }
}

extension ProviderFailure {
    public enum WorkState: String, Codable, Sendable {
        case nothingRan = "nothing ran"
        case ranPartly = "ran partly"
        case outcomeUnknown = "outcome unknown"
    }

    public struct Report: Error, Codable, Equatable, Sendable, LocalizedError, ProviderFailureWrapping {
        public let cause: ProviderFailure
        public let work: WorkState
        public init(cause: ProviderFailure, work: WorkState) {
            self.cause = cause
            self.work = work
        }
        public var providerFailureCause: Error { cause }
        public var providerWorkState: WorkState? { work }
        public var errorDescription: String? {
            (cause.errorDescription ?? "The reply could not be completed.") + " Work: " + work.rawValue + "."
        }
        public var userDescription: String {
            (cause.errorDescription ?? "The reply could not be completed.")
                + (work == .ranPartly ? " Some steps had already run before it stopped." : "")
        }
    }

    public static func report(_ error: Error, work: WorkState? = nil) -> Report? {
        guard let cause = classify(error) else { return nil }
        func observed(_ error: Error) -> WorkState? {
            guard let wrapper = error as? any ProviderFailureWrapping else { return nil }
            return wrapper.providerWorkState ?? observed(wrapper.providerFailureCause)
        }
        return Report(
            cause: cause,
            work: work ?? observed(error) ?? .outcomeUnknown
        )
    }
}
