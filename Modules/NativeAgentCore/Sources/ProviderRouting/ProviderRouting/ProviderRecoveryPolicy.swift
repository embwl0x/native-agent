import Foundation
import NativeAgentCore
// Blueprint: | `ProviderRecoveryPolicy.swift` | `ProviderRecoveryPolicy`: typed failure classification and descriptions |

public enum ProviderRecoveryPolicy {
    enum Reconnect: Sendable {
        case network
        case provider
    }

    /// A lost connection reconnects when the network returns and an overloaded provider gets one immediate reconnect; a rate limit is the
    /// provider's answer, so the turn stops and says when the provider serves again. No reconnect sleeps on a clock.
    static func reconnect(_ error: Error) -> Reconnect? {
        switch ProviderFailure.classify(error) {
        case .network?, .offline?: return .network
        case .overloaded?: return .provider
        default: return nil
        }
    }

    public static func isRecoverable(_ error: Error) -> Bool {
        if let wrapped = error as? any ProviderFailureWrapping {
            return isRecoverable(wrapped.providerFailureCause)
        }
        switch ProviderFailure.classify(error) {
        case .network, .offline, .noReply, .overloaded, .rateLimited: return true
        default: return false
        }
    }

    public static func isContextOverflow(_ error: Error) -> Bool {
        ProviderFailure.classify(error) == .contextTooLong
    }

    public static func userMessage(_ error: Error) -> String? {
        if let stopped = error as? ProviderRecovery.Stopped { return stopped.errorDescription }
        if let repair = (error as? ProviderFailure.Diagnostic)?.repair { return repair.message }
        if let report = error as? ProviderFailure.Report { return report.userDescription }
        if let wrapped = error as? any ProviderFailureWrapping { return userMessage(wrapped.providerFailureCause) }
        if let error = error as? LLMError { return error.errorDescription }
        return ProviderFailure.classify(error)?.errorDescription
    }
}
