import Foundation
import CryptoKit
// Blueprint: | `TurnRunner+RuntimeHelpers.swift` | Hash recalled-memory identities for response context comparison |

extension TurnRunner {
    nonisolated static func contextFingerprint(recalledIds: [String]) -> String? {
        guard !recalledIds.isEmpty else { return nil }
        let joined = recalledIds.sorted().joined(separator: ",")
        guard let bytes = joined.data(using: .utf8) else { return nil }
        let digest = SHA256.hash(data: bytes)
        return String(digest.map { String(format: "%02x", $0) }.joined().prefix(16))
    }

}
