import Foundation
// Blueprint: | `NativeAgentLaunchArgumentPresentation.swift` | Launch argument decoding for pairing and local alerts |

/// Only process arguments may supply launch hooks; lifecycle code owns one-shot execution.
enum NativeAgentLaunchArgumentPresentation {
    struct TestNotification: Equatable {
        let title: String
        let body: String
    }

    static func pairingSecret(from arguments: [String]) -> Data? {
        guard let encoded = value(after: "-pairingSecretBase64", in: arguments),
              let secret = Data(base64Encoded: encoded),
              secret.count == 32
        else { return nil }
        return secret
    }

    static func testNotification(from arguments: [String]) -> TestNotification? {
        guard arguments.contains("-sendTestNotification") else { return nil }
        return TestNotification(
            title: value(after: "-notificationTitle", in: arguments) ?? "NativeAgent test notification",
            body: value(after: "-notificationBody", in: arguments) ?? "Local notifications are working on this iPhone."
        )
    }

    static func value(after flag: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
        let value = arguments[index + 1].trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}
