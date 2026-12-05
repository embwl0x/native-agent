import Foundation
// Blueprint: | `BrowserOperationStoreError.swift` | Browser run validation, transition and storage errors |

public enum BrowserOperationStoreError: Error, LocalizedError, Sendable, Equatable {
    case invalidIdentity
    case invalidURL
    case invalidDomain
    case invalidDeadline
    case invalidRequestDigest
    case conflictingIdempotencyKey
    case runNotFound
    case invalidTransition
    case corruptRunsDocument
    case invalidTransitionMetadata(runID: String)
    case invalidCanonicalRun(runID: String, field: String)
    case capacityExceeded
    case recoveryUnavailable(String)

    public var errorDescription: String? {
        if case .recoveryUnavailable(let cause) = self {
            return """
                browser_operation_recovery_unavailable: Browser actions are unavailable: \(cause). Preserve and repair \
                native_power/browser/runs.json and the named projection feed under the app data root, reconcile unknown effects by observing \
                the existing page, then restart NativeAgent to recover. Do not reopen an uncertain URL; other surfaces remain available.
                """
        }
        if case .corruptRunsDocument = self {
            return "The canonical browser runs document is unreadable or is not an array; original bytes retained."
        }
        if case .invalidCanonicalRun(let runID, let field) = self {
            return "Browser run \(runID) has invalid \(field); canonical bytes retained."
        }
        if case .invalidTransitionMetadata(let runID) = self {
            return "Browser run \(runID) has invalid or exhausted transition metadata; canonical bytes retained."
        }
        return nil
    }
}
