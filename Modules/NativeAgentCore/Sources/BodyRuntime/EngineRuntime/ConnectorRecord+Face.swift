import Foundation
import NativeAgentShared
import DeskCore
// Blueprint: | `ConnectorRecord+Face.swift` | Present connector records as readiness, row words and attention |

extension ConnectorRecord {
    var connectionState: ConnectorFaceState { .resolve(self) }
    var connectionReadFailed: Bool {
        authState == "failed" || healthStatus.map { ["failed", "unavailable"].contains($0) } == true
    }
    /// Asks the user for something: a failed read, or sign-in, setup, permission or a check. Never checked is not asking: a working
    /// connector with no receipt yet (Telegram on, Shortcuts, Browser) reads "Not checked" and waits quietly.
    var needsConnectionAttention: Bool {
        connectionReadFailed || connectionState == .needsAuth
    }
    var hasLiveConnectionProof: Bool {
        enabled && connectionState == .live
            && healthStatus.map { ["ok", "healthy", "connected", "active", "live"].contains($0.lowercased()) } == true
    }

    public var connectionStatusText: String {
        let health = healthStatus?.trimmingCharacters(in: .whitespacesAndNewlines)
        let auth = authState?.trimmingCharacters(in: .whitespacesAndNewlines)
        switch connectionState {
        case .unverified:
            return auth.map { [ConnectorHealthDecay.configuredAuth, "connected", "not_required"].contains($0.lowercased()) } == true
                ? "Set up · Not checked" : "Not checked"
        case .planned: return "Not available yet"
        case .ready: return "Ready"
        case .comingSoon: return "Coming soon"
        case .needsAuth:
            switch health?.lowercased() {
            case "needs_permission": return "Needs permission"
            case "needs_probe", "probe_needed": return "Needs a check"
            case "needs_config", "needs_setup": return "Needs setup"
            default: return "Needs sign-in"
            }
        case .live: return "Connected"
        case .unknown: return Self.plainConnectionStatus(health ?? auth ?? "unknown")
        }
    }

    static func plainConnectionStatus(_ value: String) -> String {
        switch value.lowercased() {
        case "needs_auth", "auth_required", "needs_sign_in": "Needs sign-in"
        case "connected", "live", "ok", "healthy": "Connected"
        case "ready": "Ready"
        case "connecting", "starting": "Connecting"
        case "disconnected", "offline": "Disconnected"
        case "disabled": "Off"
        case "failed", "error", "unavailable": "Unavailable"
        default: "Not checked"
        }
    }

    var connectionAccessLabel: String? {
        switch riskClass {
        case "network_read": "Reads the web"
        case "network_write": "Can change things online"
        case "file_access": "Reads your files"
        default: nil
        }
    }

    var connectionDescription: String {
        switch id {
        case "shortcuts": "Run Apple Shortcuts for Desk tasks, Diagnostics, status, and chat."
        case "telegram": "Talk with me from Telegram. Only people and group chats you approve can message me, and everyone in an approved group can."
        case "browser": "I browse in a window you can watch, and keep a record of what I looked at."
        case "local_files": "Folders you have approved as workspaces, which I can search and read."
        default: description
        }
    }
}
