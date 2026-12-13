import Foundation
// Blueprint: | `OAuthLoopbackCallbackPolicy.swift` | Loopback listener errors and callback target validation |

public enum OAuthLoopbackCallbackError: LocalizedError {
    case canceled
    case alreadyWaiting
    case socket(String)

    public var errorDescription: String? {
        switch self {
        case .canceled:
            return "oauth_sign_in_cancelled: The sign-in listener was cancelled. Leave sign-in stopped; no further action is needed."
        case .alreadyWaiting:
            return "oauth_callback_already_waiting: This sign-in already has a callback listener waiting. Complete the sign-in already open in the browser."
        case .socket(let message):
            return """
                oauth_callback_socket_failed: \(message) Inspect this local socket error and correct the loopback listener before starting a new sign-in \
                from its original control.
                """
        }
    }
}


public enum OAuthLoopbackCallbackPolicy {
    static func callbackURL(
        target: String,
        path: String,
        port: UInt16
    ) -> URL? {
        guard target.hasPrefix("/"),
              let url = URL(string: "http://127.0.0.1:\(port)\(target)"),
              url.path == path else {
            return nil
        }
        return url
    }

}
