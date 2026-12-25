import Foundation
import NativeAgentCore
// Blueprint: | `ProviderRecoveryPolicy.swift` | `ProviderRecoveryPolicy`: typed failure classification and descriptions |

public enum ProviderRecoveryPolicy {
    static func unanswered(_ error: Error) -> Bool {
        switch ProviderFailure.classify(error) {
        case .network?, .offline?, .overloaded?: return true
        default: return false
        }
    }

    public static func isContextOverflow(_ error: Error) -> Bool {
        ProviderFailure.classify(error) == .contextTooLong
    }

    public static func userMessage(_ error: Error) -> String? {
        if let repair = (error as? ProviderFailure.Diagnostic)?.repair { return repair.message }
        if let report = error as? ProviderFailure.Report { return report.userDescription }
        if let wrapped = error as? any ProviderFailureWrapping { return userMessage(wrapped.providerFailureCause) }
        if let error = error as? LLMError { return error.errorDescription }
        return ProviderFailure.classify(error)?.errorDescription
    }
}
