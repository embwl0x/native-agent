import Foundation
import PersistenceCore
import SenseCore
// Blueprint: | `NativeOAuthFlow+InlineSetupFeedback.swift` | Redacted OAuth inline setup outcome and failure feedback |

extension NativeOAuthFlow {
    public enum InlineSetupOutcome: Sendable {
        case saveFailed(String)
        case slackSaved
        case telegramSaved(username: String, testReply: TestReply)

        public enum TestReply: Sendable {
            case notAttempted, sent, unconfirmed
        }
    }

    public nonisolated static func inlineSetupFailureReason(
        _ raw: String, service: String, secret: String = "token", typed: [String] = []
    ) -> String {
        var logged = TurnTraceRedactor.redactText(raw)
        for value in typed where value.count >= 6 {
            logged = logged.replacingOccurrences(of: value, with: "[redacted]")
        }
        nativeLog("%@", "[inline-setup] \(service) failed: \(logged)")
        let text = raw.lowercased()
        func has(_ words: String...) -> Bool { words.contains { text.contains($0) } }
        if has("at least one allowed", "allowed chat id", "allowed user id", "allowlist") {
            return "\(service) needs a valid allowed chat, channel or user ID. Check the IDs, then try again."
        }
        if has("could not connect", "couldn't connect", "cannot connect", "network connection",
               "timed out", "offline", "not connected to the internet", "hostname", "could not be found",
               "unreachable") {
            return "Couldn't reach \(service). Check your internet connection, then try again."
        }
        if has("401", "reject", "unauthorized", "such as", "botfather", "isn't a setup token",
               "enter a valid", "not a valid", "invalid_auth", "invalid token", "invalid api key",
               "incorrect api key", "didn't accept", "not_authed", "bad credentials") {
            return "\(service) rejected the \(secret). Check it's pasted in full, then try again."
        }
        if has("scope", "permission", "forbidden", "403", "not accessible") {
            return "\(service) is missing a permission or scope this needs. Add it in \(service), then try again."
        }
        return "\(service): other error (details in the app log)."
    }

}
