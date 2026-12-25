import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
import DeskCore
import CoreGraphics
import AppKit
import ApplicationServices
import UserNotifications
import CoreGraphics
import AppKit
import ApplicationServices
import UserNotifications
// Blueprint: | `MacControlSensitivePathFence.swift` | `MacControlSensitivePathFence`: Protect data, OS/store mutation and parent paths without widening read fences |


public enum MacControlSensitivePathFence {
    static let mcpServerConfig = "mcp/servers.json"
    static let jevCredential = ["jev", "credential.json"]
    static let peerAccounts = ["agents", "peers.json"]
    static let peerClaims = ["agents", "peer-claims"]
    static let asked = ["asked"]
    static let approvals = ["workflows", "approvals"]
    static let memoryVault = ["memory", "vault"]
    static let remoteIdentities = ["nextgen", "remote"]

    public static let bannedDataRootFiles: [String] = [
        "config.json",
        "trust_policy.json",
        "trust.json",
        "macctl_bridge.json",
        "browser_ipc_token",
        "browser_ipc.json",
        "auth.json",
        "credentials.json",
        "icloud_pairing_secret.bin",
        "pairing_secret.bin",
        ".manifest_signing_key",
        "config/config.json",
        "telegram/config.json",
        "research/config.json",
        "auto_doctor/config.json",
        "tools/.manifest_signing_key",
        "catalog/.pack_signing_key",
        mcpServerConfig,
    ]

    public static let bannedHomePrefixes: [String] = [
        ".config/claude-bridge",
        InstallPaths.current.bridgeConfigRelativePath + "/claude-bridge",
        ".ssh",
        ".gnupg",
        ".aws",
        ".codex/auth.json",
        "Library/Keychains",
        "Library/Accounts",
        "Library/Application Support/AddressBook",
        "Library/Application Support/CallHistoryDB",
        "Library/Application Support/CloudDocs",
        "Library/Application Support/com.apple.TCC",
        "Library/Application Support/Knowledge",
        "Library/Application Support/SyncServices",
        "Library/Messages",
        "Library/Mail",
        "Library/Calendars",
        "Library/Containers/com.apple.Home",
        "Library/Containers/com.apple.reminders",
        "Library/Group Containers/group.com.apple.reminders",
        "Library/Group Containers/group.com.apple.notes",
        "Library/Mobile Documents",
        "Library/Safari",
        "Pictures/Photos Library.photoslibrary",
    ]

    public static let bannedDataRootSegments: [[String]] = [
        ["oauth"],
        ["oauth_tokens"],
        ["providers"],
        ["trust"],
        ["pairings"],
        ["secrets"],
        ["security"],
        peerAccounts,
        peerClaims,
        asked,
        approvals,
        remoteIdentities,
        memoryVault,
        ["codex_home"],
        ["codex_child_home"],
        ["senses", "ledger"],
        ["senses", "news"],
        ["senses", "granted"],
        jevCredential,
    ]

    public static let protectedSystemMutationPrefixes: [String] = [
        "/System",
        "/bin",
        "/sbin",
        "/usr/bin",
        "/usr/sbin",
        "/usr/lib",
        "/usr/libexec",
        "/Applications",
        "/Library/LaunchAgents",
        "/Library/LaunchDaemons",
        "/Library/PrivilegedHelperTools",
        "/Library/StartupItems",
        "/private/etc",
        "/private/var/db",
        "/private/var/root",
        "/etc",
        "/var/db",
        "/var/root",
    ]

    private static var swiftDataRootPath: String {
        PersistenceCore.defaultDataRoot().path
    }

    public static func credentialRoots(dataRoot: URL) -> [URL] {
        SenseSandboxProfile.credentialRoots + [ManifestSigner(dataRoot: dataRoot).keyPath]
            + ["providers", "codex_home", "codex_child_home"].map { dataRoot.appendingPathComponent($0, isDirectory: true) }
            + [DataRootLives.next(beside: dataRoot), DataRootLives.earlier(beside: dataRoot)]
    }

    public static func isCredentialPath(_ path: URL, dataRoot: URL = PersistenceCore.defaultDataRoot()) throws -> Bool {
        let roots = credentialRoots(dataRoot: dataRoot) + ["oauth", "secrets"].map { dataRoot.appendingPathComponent($0, isDirectory: true) }
        return try SenseSandboxProfile.containsResolved(path, roots: roots)
    }

    public static func reason(forPath rawPath: String) -> String? {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "empty path" }
        let expanded = (trimmed as NSString).expandingTildeInPath
        return checkSingle(path: expanded)
    }

    public static func mutationReason(forPath rawPath: String) -> String? {
        if let reason = reason(forPath: rawPath) { return reason }
        let expanded = (rawPath as NSString).expandingTildeInPath
        return checkSingle(path: expanded, includingProtectedDescendants: true)
    }

    public static func protectedSystemMutationReason(forPath rawPath: String, write: Bool = true, includingProtectedDescendants: Bool = true) -> String? {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "protected_system_path_denied: empty path" }
        let expanded = (trimmed as NSString).expandingTildeInPath
        let path = normalizedPath(expanded)
        let ownedStores = ["mac_control", "her_screen", "activity_watch", "experiences",
                           "mac_control_audit.jsonl"]
        let roots = [swiftDataRootPath, NSHomeDirectory() + "/Library/Application Support/NativeAgent"]
        let prefixes = (protectedSystemMutationPrefixes + (write ? roots.flatMap { root in
            ownedStores.map { (root as NSString).appendingPathComponent($0) }
                + [DataRootLives.next(beside: URL(fileURLWithPath: root)).path, DataRootLives.earlier(beside: URL(fileURLWithPath: root)).path]
        } : [])).map { (raw: $0, normalized: normalizedPath($0)) }
        if let prefix = prefixes.first(where: {
            NativeAgentWorkspaceRoot.relativePath(path, under: $0.normalized) != nil
                || (includingProtectedDescendants && NativeAgentWorkspaceRoot.relativePath($0.normalized, under: path) != nil)
        }) {
            return "protected_system_path_denied: \(prefix.raw)"
        }
        return nil
    }

    private static func normalizedPath(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path.lowercased()
    }

    private static func checkSingle(path: String, includingProtectedDescendants: Bool = false) -> String? {
        let target = normalizedPath(path)
        func protected(_ full: String) -> Bool {
            let root = normalizedPath(full)
            return NativeAgentWorkspaceRoot.relativePath(target, under: root) != nil
                || (includingProtectedDescendants && NativeAgentWorkspaceRoot.relativePath(root, under: target) != nil)
        }
        let home = (NSHomeDirectory() as NSString).expandingTildeInPath
        for prefix in bannedHomePrefixes {
            let fullPrefix = (home as NSString).appendingPathComponent(prefix)
            if protected(fullPrefix) {
                return "sensitive_path_denied: \(prefix)"
            }
        }

        let dataRootCandidates: [String] = [
            swiftDataRootPath,
            (home as NSString).appendingPathComponent("Library/Application Support/NativeAgent"),
        ]
        for rootRaw in dataRootCandidates {
            for file in bannedDataRootFiles {
                let full = normalizedPath((rootRaw as NSString).appendingPathComponent(file))
                if target == full
                    || (includingProtectedDescendants && NativeAgentWorkspaceRoot.relativePath(full, under: target) != nil) {
                    return "sensitive_path_denied: data/\(file)"
                }
            }
            let root = normalizedPath(rootRaw)
            if let relative = DataRootLives.relativePath(target, inLivesBeside: root),
               let reason = checkSingle(path: root + "/" + relative, includingProtectedDescendants: includingProtectedDescendants) {
                return reason
            }
            if let relative = NativeAgentWorkspaceRoot.relativePath(target, under: root), !relative.isEmpty {
                if let payload = relative.range(of: "^backups/[^/]+/data/", options: .regularExpression),
                   let reason = checkSingle(path: root + "/" + relative[payload.upperBound...], includingProtectedDescendants: includingProtectedDescendants) {
                    return reason
                }
                let parts = relative.split(separator: "/")
                if isConnectorCredential(relative)
                    || (includingProtectedDescendants && parts.first == "connectors" && parts.count <= 2) {
                    return "sensitive_path_denied: data/\(relative)"
                }
            }
            for segs in bannedDataRootSegments {
                let full = (rootRaw as NSString).appendingPathComponent(segs.joined(separator: "/"))
                if protected(full) {
                    return "sensitive_path_denied: data/\(segs.joined(separator: "/"))"
                }
            }
        }

        return nil
    }

    private static func isConnectorCredential(_ relative: String) -> Bool {
        let parts = relative.split(separator: "/")
        return parts.count == 3 && parts[0] == "connectors"
            && ["auth.json", "credential.json", "credentials.json"].contains(String(parts[2]))
    }
}
