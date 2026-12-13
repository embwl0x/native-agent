import Foundation
// Blueprint: | `NativeOAuthCallbackPolicy.swift` | NativeOAuthFlow callback query parsing, provider errors and exact state validation |

extension NativeOAuthFlow {
    public enum LoopbackCallback: Sendable {
        case code(String)
        case declined(String)

        var pageMessage: String {
            switch self {
            case .code: "Finishing sign-in — return to NativeAgent."
            case .declined: "Sign-in didn't finish — return to NativeAgent to try again."
            }
        }
    }

    static func checkedLoopbackCallback(_ url: URL, expectedState: String) -> LoopbackCallback? {
        guard let query = callbackQuery(url),
              callbackMatchesState(query.state, expectedState: expectedState) else { return nil }
        if let error = query.error {
            guard !error.isEmpty else { return nil }
            return .declined(providerErrorMessage(error, detail: query.errorDescription))
        }
        guard let code = query.code, !code.isEmpty else { return nil }
        return .code(code)
    }

    public enum CallbackValidation {
        case code(String)
        case failure(String)
    }

    public static func validateCallback(
        _ url: URL, expectedState: String,
        providerErrorMessage: (String) -> String = { "Provider returned error: \($0)" },
        missingCodeMessage: String = "Provider did not return an authorization code."
    ) -> CallbackValidation {
        let (code, returnedState, providerError) = parseCallback(url)
        if let providerError = providerError {
            return .failure(providerErrorMessage(providerError))
        }
        guard let code = code, !code.isEmpty else {
            return .failure(missingCodeMessage)
        }
        guard callbackMatchesState(returnedState, expectedState: expectedState) else {
            return .failure("OAuth state mismatch — possible CSRF; aborting.")
        }
        return .code(code)
    }

    static func callbackMatchesState(_ state: @autoclosure () -> String?, expectedState: String) -> Bool {
        !expectedState.isEmpty && state() == expectedState
    }

    public static func parseCallback(_ url: URL)
        -> (code: String?, state: String?, error: String?)
    {
        guard let query = callbackQuery(url) else {
            return (nil, nil, "Invalid callback URL")
        }
        if let error = query.error {
            return (nil, query.state, providerErrorMessage(error, detail: query.errorDescription))
        }
        return (query.code, query.state, nil)
    }

    private static func providerErrorMessage(_ error: String, detail: String?) -> String {
        detail.map { "\(error): \($0)" } ?? error
    }

    private static func callbackQuery(_ url: URL)
        -> (code: String?, state: String?, error: String?, errorDescription: String?)?
    {
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let items = comps.queryItems ?? []
        var code: String?
        let states = items.filter { $0.name == "state" }
        let state = states.count == 1 ? states[0].value : nil
        var providerErr: String?
        var providerErrDetail: String?
        for item in items {
            switch item.name {
            case "code":              code = item.value
            case "error":             providerErr = item.value
            case "error_description": providerErrDetail = item.value
            default: break
            }
        }
        return (code, state, providerErr, providerErrDetail)
    }
}
