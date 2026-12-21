import Foundation
import NativeAgentShared
// Blueprint: | `ConnectorFaceState.swift` | Resolve connector readiness for presentation |

struct ConnectorFaceState {
    private static let failureStatuses = ["failed", "error", "unavailable"]

    enum Readiness: Int {
        case live, ready, unverified, planned, needsAuth, comingSoon, unknown
    }

    let readiness: Readiness
    let readFailed: Bool
    var needsAttention: Bool { readFailed || readiness == .needsAuth }
    private let auth: String?
    private let health: String?
    private let lastChecked: Date?

    init(_ connector: ConnectorRecord) {
        let auth = connector.authState?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let health = connector.healthStatus?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let failed = auth == "failed" || health == "failed"
        self.auth = auth
        self.health = health
        lastChecked = NativeTimestampFormat.parseTrimmedISO8601FractionalFirst(connector.lastCheckedAt)
        readFailed = failed || health.map { Self.failureStatuses.contains($0) } == true
        readiness = Self.readiness(auth: auth, health: health, failed: failed)
    }

    private static func readiness(auth: String?, health: String?, failed: Bool) -> Readiness {
        if auth == "coming_soon" || health == "coming_soon" { return .comingSoon }
        if health == ConnectorHealthDecay.unverifiedHealth { return .unverified }
        if failed { return .unknown }
        if auth.map({ ["connected_unverified", "not_connected", "needs_auth"].contains($0) }) == true
            || health.map({ ["needs_auth", "needs_probe", "needs_permission", "probe_needed", "needs_config", "needs_setup"].contains($0) }) == true {
            return .needsAuth
        }
        if health.map({ ["ok", "healthy", "connected", "active", "live"].contains($0) }) == true { return .live }
        if health == "ready" { return auth == "planned" ? .planned : .ready }
        if health == nil || health == "unknown" || health == "" { return .unverified }
        return .unknown
    }

    private var checkDueSince: String? {
        guard !readFailed, health == ConnectorHealthDecay.unverifiedHealth, let lastChecked else { return nil }
        return lastChecked.formatted(date: .abbreviated, time: .shortened)
    }

    private var setUp: Bool {
        !readFailed && readiness == .unverified
            && auth.map({ [ConnectorHealthDecay.configuredAuth, "connected", "not_required"].contains($0) }) == true
    }

    var statusDetail: String? {
        if let checkDueSince { return "Last checked " + checkDueSince + "." }
        return setUp ? "It's set up." : nil
    }

    var statusSentence: String {
        if let checkDueSince { return "Check due; last checked " + checkDueSince + "." }
        return setUp ? "It's set up; I haven't checked it yet." : statusText + "."
    }

    var statusText: String {
        if readFailed { return "Unavailable" }
        switch readiness {
        case .unverified: return checkDueSince == nil ? "Not checked" : "Check due"
        case .planned: return "Not available yet"
        case .ready: return "Ready"
        case .comingSoon: return "Coming soon"
        case .needsAuth:
            switch health {
            case "needs_permission": return "Needs permission"
            case "needs_probe", "probe_needed": return "Needs a check"
            case "needs_config", "needs_setup": return "Needs setup"
            default: return "Needs sign-in"
            }
        case .live: return "Connected"
        case .unknown: return Self.plainStatus(health ?? auth ?? "unknown")
        }
    }

    static func plainStatus(_ value: String) -> String {
        let status = value.lowercased()
        if failureStatuses.contains(status) { return "Unavailable" }
        return switch status {
        case "needs_auth", "auth_required", "needs_sign_in": "Needs sign-in"
        case "connected", "live", "ok", "healthy": "Connected"
        case "ready": "Ready"
        case "connecting", "starting": "Connecting"
        case "disconnected", "offline": "Disconnected"
        case "disabled": "Off"
        default: "Not checked"
        }
    }
}
