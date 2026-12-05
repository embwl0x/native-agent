import NativeAgentCore
import PersistenceCore
// Blueprint: | `PartReachGrant.swift` | Sealed part file reach grants and their path checks |

public enum PartReachGrant: Hashable, Sendable {
    public enum StaticFlag: String, Sendable {
        case appDataRead = "app_data_read", appDataWrite = "app_data_write", networkLocalhost = "network_localhost"
        case networkPublic = "network_public", computerFiles = "computer_files", arbitraryFileWrite = "arbitrary_file_write"
        case network, shell, model, calendar, reminders, contacts, hands, screenWatch = "screen.watch"
    }
    case flag(StaticFlag), secret(String), appRead(String), appWrite(String), appURL(String, String)

    public init?(_ name: String) {
        if let flag = StaticFlag(rawValue: name) { self = .flag(flag); return }
        let parts = name.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let value = String(parts[1])
        if parts[0] == "secret", Keyring.validName(value) { self = .secret(value); return }
        if parts[0] == "app_url" {
            let target = value.split(separator: ":", omittingEmptySubsequences: false)
            guard target.count == 2, let bundleID = OpenURLClassification.normalizedBundleID(String(target[0])),
                  let scheme = OpenURLClassification.normalizedScheme(String(target[1])),
                  OpenURLClassification.classify(bundleID: bundleID, scheme: scheme) != .forbidden else { return nil }
            self = .appURL(bundleID, scheme)
            return
        }
        guard Self.isAppID(value) else { return nil }
        switch parts[0] {
        case "app_read": self = .appRead(value)
        case "app_write": self = .appWrite(value)
        default: return nil
        }
    }
    static func isAppID(_ value: String) -> Bool {
        !value.isEmpty && value.allSatisfy { $0.isLetter || $0.isNumber || "._-".contains($0) }
    }
    public static func parse(_ names: [String]) throws -> Set<Self> {
        var grants = Set<Self>()
        for name in names {
            guard let grant = Self(name) else {
                throw AbilityStore.headerFailure("reach.capabilities", accepted: "known reach names; use app {find:\"ability.save\"} for declarations",
                    detail: "Unknown reach name: \(name).")
            }
            grants.insert(grant)
        }
        return grants
    }
    public var agentOwned: Bool {
        switch self {
        case .appRead: true
        case .flag(let flag): CapabilitySet.agentReach.contains(wireName: flag.rawValue)
        default: false
        }
    }
}
