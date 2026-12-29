import CryptoKit
import Darwin
import Foundation
import NativeAgentShared
// Blueprint: | `PKCE.swift` | PKCE verifier and SHA-256 challenge generation |

public struct PKCE {
    public let verifier: String
    public let challenge: String

    public static func generate() -> PKCE {
        var bytes = [UInt8](repeating: 0, count: 32)
        unsafe arc4random_buf(&bytes, bytes.count)
        let verifier = Data(bytes).base64URLEncodedString()
        let digest = SHA256.hash(data: Data(verifier.utf8))
        let challenge = Data(digest).base64URLEncodedString()
        return PKCE(verifier: verifier, challenge: challenge)
    }
}
