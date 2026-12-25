import Foundation
// Blueprint: | `ProviderFailure+Refusal.swift` | What the provider says blocked the request and whether a time names a reset or a requested pause, independent of retry policy |

extension ProviderFailure {
    static func modelListIssue(_ code: Int, data: Data, provider: String) -> String {
        let failure = http(status: code, detail: wireDetail(data), provider: provider, error: errorObject(data))
        switch failure {
        case .authExpired: return "the service rejected this key. Check the connection in Accounts"
        case .overloaded: return "the service is busy"
        case .rateLimited, .quotaExceeded, .billingNotConfigured, .requestRejected(_?):
            return failure.reason(for: provider).brief
        default: return "the service declined the model list request"
        }
    }

    public enum Reason: String, Codable, Sendable {
        case balance, keyLimit, busyBudget, requestBudget, traffic, window, signIn, key, billing, unknown

        static func reported(provider: String, status: Int?, error: [String: Any]?, detail: String) -> Self? {
            if provider == "deepseek" {
                if status == 402 { return .balance }
                if status == 429 { return .traffic }
            }
            if provider == "openrouter", let metadata = error?["metadata"] as? [String: Any],
               let source = metadata["limit_source"] as? String {
                switch source {
                case "openrouter_key_limit": return .keyLimit
                case "openrouter_in_flight_budget": return .busyBudget
                case "openrouter_credits": return metadata["reason"] as? String == "weight_exceeds_budget" ? .requestBudget : .balance
                case "openrouter_guardrail_rate_limit", "openrouter_free_tier_per_minute",
                     "upstream_provider_shared_pool": return .traffic
                case "openrouter_free_tier_per_day": return .window
                default: return .unknown
                }
            }
            if provider == "openrouter", status == 402 { return .unknown }
            let text = detail.lowercased().replacingOccurrences(of: "_", with: " ")
            if ["insufficient balance", "insufficient credits", "out of credits", "no credits left", "credits exhausted",
                "credits are exhausted", "credits depleted", "credit balance is too low", "not enough credits", "no remaining credits"].contains(where: text.contains) {
                return .balance
            }
            if planWindow(text) { return .window }
            if ProviderFailure.rateLimitWording(text) { return .traffic }
            return nil
        }

        static func planWindow(_ detail: String) -> Bool {
            let text = detail.lowercased().replacingOccurrences(of: "_", with: " ")
            return ["usage limit reached", "usage limit exceeded", "hit your usage limit", "reached your usage limit",
                    "weekly limit reached", "plan limit reached"].contains(where: text.contains)
        }

        var brief: String {
            switch self {
            case .balance: "low balance"
            case .keyLimit: "key limit"
            case .busyBudget: "budget in use"
            case .requestBudget: "over budget"
            case .traffic: "rate limit"
            case .window: "plan limit"
            case .signIn: "sign-in needed"
            case .key: "key needed"
            case .billing: "no billing"
            case .unknown: "reason unknown"
            }
        }

        func line(_ name: String) -> String {
            switch self {
            case .balance: "\(name) reports insufficient balance for this request."
            case .keyLimit: "\(name) says this request exceeds the key's limit."
            case .busyBudget: "\(name) says other requests are using the available budget."
            case .requestBudget: "\(name) says this request alone exceeds the budget."
            case .traffic: "\(name) reports too many requests."
            case .window: "\(name) is at its plan limit."
            case .signIn: "I need to sign in to \(name) again."
            case .key: "I need a working key for \(name)."
            case .billing: "Billing isn't set up for \(name)."
            case .unknown: "\(name) declined my request. I don't know why."
            }
        }
    }

    public enum Timing: Codable, Equatable, Sendable {
        case reset(Date)
        case pause(Date)

        var date: Date {
            switch self {
            case .reset(let date), .pause(let date): date
            }
        }

        var line: String {
            switch self {
            case .reset(let date): "It resets at \(ProviderHold.clock(date))."
            case .pause(let date): "It asked me to wait until \(ProviderHold.clock(date))."
            }
        }
    }

    var timing: Timing? {
        switch self {
        case .rateLimited(_, _, let timing), .quotaExceeded(_, _, let timing): timing
        default: nil
        }
    }

    var reportedReason: Reason? {
        switch self {
        case .rateLimited(_, let reason, _), .quotaExceeded(_, let reason, _), .requestRejected(let reason): reason
        default: nil
        }
    }

    func reason(for provider: String) -> Reason {
        switch self {
        case .billingNotConfigured: .billing
        case .codexCLISessionExpired: .signIn
        case .authExpired: NativeOAuthFlow.signInControl(providerID: provider) == nil ? .key : .signIn
        default: reportedReason ?? .unknown
        }
    }

    func explained(by reason: Reason?, timing: Timing? = nil) -> Self {
        switch self {
        case .rateLimited(let seconds, let prior, let time):
            return .rateLimited(retryAfter: seconds, reason: reason ?? prior, timing: timing ?? time)
        case .quotaExceeded(let seconds, let prior, let time):
            return .quotaExceeded(retryAfter: seconds, reason: reason ?? prior, timing: timing ?? time)
        case .requestRejected:
            guard let reason, reason != .unknown else { return self }
            return .requestRejected(reason: reason)
        default: return self
        }
    }
}
