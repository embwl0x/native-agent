import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `TrustPolicyActions.swift` | `TrustPolicyActions`, `macIntegrationPatch` |


public struct TrustPolicyActions: Sendable {
    private let dataRoot: URL

    public init(dataRoot: URL) {
        self.dataRoot = dataRoot
    }

    private func postTrustWrite(body: [String: Any]) async throws -> TrustPolicy {
        try await TrustPolicyToolWriter.applyTrustPolicyPatch(body: body, dataRoot: dataRoot)
    }

    public func saveChromeControlEnabled(_ enabled: Bool) async throws -> TrustPolicy {
        try await postTrustWrite(body: [
            "chromeControlPolicy": ["enabled": enabled]
        ])
    }

    public func saveKillSwitchEnabled(_ enabled: Bool) async throws -> TrustPolicy {
        try await postTrustWrite(body: [
            "securityPolicy": ["killSwitchEnabled": enabled]
        ])
    }

    package static func macIntegrationPatch(_ preset: String) -> [String: Any] {
        let normalized = preset.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: "-", with: "_")
        if normalized == "full" || normalized == "full_mac" {
            return [
                "permissionLevel": "full_mac_os",
                "autonomyDefault": "workspace_autonomous",
                "developerMode": true,
                "filePolicy": [
                    "requireBackupBeforeWrite": true,
                    "outsideWorkspaceDefault": "allow",
                ],
                "macControlPolicy": Self.macControlPolicyForAccessMode("full", remoteFromIosAllowed: true, developerMode: true),
            ]
        }

        let filePolicy: [String: Any] = [
            "requireBackupBeforeWrite": true,
            "outsideWorkspaceDefault": "deny",
        ]

        return switch normalized {
        case "off", "disable", "disabled", "read_only":
            [
                "permissionLevel": "strict",
                "autonomyDefault": "supervised",
                "developerMode": false,
                "filePolicy": filePolicy,
                "macControlPolicy": Self.macControlPolicyForAccessMode("read_only", remoteFromIosAllowed: false),
            ]
        case "watch", "watch_only":
            [
                "permissionLevel": "balanced",
                "autonomyDefault": "supervised",
                "developerMode": false,
                "filePolicy": filePolicy,
                "macControlPolicy": MacControlPolicyWireSnapshot(enabled: true, remoteFromIosAllowed: true).wireValue,
            ]
        default:
            [
                "permissionLevel": "balanced",
                "autonomyDefault": "workspace_autonomous",
                "developerMode": false,
                "filePolicy": filePolicy,
                "macControlPolicy": Self.macControlPolicyForAccessMode("workspace", remoteFromIosAllowed: true),
            ]
        }
    }

    public static func macControlPolicyForAccessMode(_ mode: String, remoteFromIosAllowed: Bool = false, developerMode: Bool = false) -> [String: Any] {
        TrustAccessModeCapabilityCatalog.macControlWireValue(
            for: mode,
            remoteFromIosAllowed: remoteFromIosAllowed,
            developerMode: developerMode
        )
    }
}
