import Foundation
// Blueprint: | `NativeAgentLaunchArgumentPresentation.swift` | Launch argument decoding for pairing |

enum NativeAgentLaunchArgumentPresentation {
    static func pairingSecret(from arguments: [String]) -> Data? {
        guard let encoded = value(after: "-pairingSecretBase64", in: arguments),
              let secret = Data(base64Encoded: encoded),
              secret.count == 32
        else { return nil }
        return secret
    }

    static func value(after flag: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
        let value = arguments[index + 1].trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}
