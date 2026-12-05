import Foundation
// Blueprint: | `ConnectorFaceState.swift` | Resolve connector readiness for presentation |

enum ConnectorFaceState: Int {
    case live, ready, unverified, planned, needsAuth, comingSoon, unknown

    static func resolve(_ connector: ConnectorRecord) -> Self {
        let auth = connector.authState?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let health = connector.healthStatus?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if auth == "coming_soon" || health == "coming_soon" { return .comingSoon }
        if health == ConnectorHealthDecay.unverifiedHealth { return .unverified }
        if auth == "failed" || health == "failed" { return .unknown }
        if auth.map({ ["connected_unverified", "not_connected", "needs_auth"].contains($0) }) == true
            || health.map({ ["needs_auth", "needs_probe", "needs_permission", "probe_needed", "needs_config", "needs_setup"].contains($0) }) == true {
            return .needsAuth
        }
        if health.map({ ["ok", "healthy", "connected", "active", "live"].contains($0) }) == true { return .live }
        if health == "ready" { return auth == "planned" ? .planned : .ready }
        if health == nil || health == "unknown" || health == "" { return .unverified }
        return .unknown
    }
}
