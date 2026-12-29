import Foundation
import Synchronization
// Blueprint: | `SentCredential.swift` | Fingerprint evidence for the credential actually sent on a call |

public final class SentCredential: Sendable {
    private let sent = Mutex<ProviderHold.Account?>(nil)

    public init() {}

    public var fingerprint: String? {
        account?.credential
    }

    var account: ProviderHold.Account? { sent.withLock { $0 } }

    func reset() { sent.withLock { $0 = nil } }

    func sending(_ request: URLRequest, owner: String?) {
        let key: String
        if let authorization = request.value(forHTTPHeaderField: "Authorization"), authorization.hasPrefix("Bearer ") {
            key = String(authorization.dropFirst("Bearer ".count))
        } else if let header = request.value(forHTTPHeaderField: "x-api-key") {
            key = header
        } else { return }
        sending(token: key, owner: owner ?? request.value(forHTTPHeaderField: "chatgpt-account-id"))
    }

    func sending(token: String, owner: String?) {
        let account = ProviderHold.Account(token: token, owner: owner)
        sent.withLock { $0 = account }
    }
}
