import Foundation
import Synchronization
// Blueprint: | `SentCredential.swift` | Fingerprint evidence for the credential actually sent on a call |

/// The fingerprint of the credential one call used, stamped by the route that used it: the header its request carried at the transport send, or the
/// account token handed to the Codex CLI. Readiness never stamps it.
public final class SentCredential: Sendable {
    private let sent = Mutex<String?>(nil)

    public init() {}

    public var fingerprint: String? {
        sent.withLock { $0 }
    }

    func sending(_ request: URLRequest) {
        let key: String
        if let authorization = request.value(forHTTPHeaderField: "Authorization"), authorization.hasPrefix("Bearer ") {
            key = String(authorization.dropFirst("Bearer ".count))
        } else if let header = request.value(forHTTPHeaderField: "x-api-key") {
            key = header
        } else { return }
        sending(token: key)
    }

    func sending(token: String) {
        let fingerprint = LLMProviderStatusFeed.fingerprint(token)
        sent.withLock { $0 = fingerprint }
    }
}
