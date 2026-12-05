import Foundation
import NativeAgentShared
import PersistenceCore
import DeskCore
// Blueprint: | `MobileTrustAction+PresetPolicy.swift` | Plan the policy changes for a mobile Trust preset |

extension MobileTrustAction.Preset {
    public static var quietWritable: [MobileTrustAction.Preset] { [.safe, .workMode, .builder] }

    public static func matching(policy: TrustPolicy, accessMode: String?) -> MobileTrustAction.Preset? {
        let fullMac = MobileTrustAction.Preset.fullMac.plan
        if accessMode == fullMac.agentAccessMode,
           policy.permissionLevel == fullMac.permissionLevel,
           (policy.filePolicy?.outsideWorkspaceDefault ?? "deny") == fullMac.outsideDefault {
            return .fullMac
        }
        return allCases.first {
            guard $0 != .fullMac else { return false }
            let plan = $0.plan
            return plan.agentAccessMode == accessMode
                && plan.permissionLevel == policy.permissionLevel
                && plan.autonomyDefault == (policy.autonomyDefault ?? "supervised")
                && plan.requireBackups == (policy.filePolicy?.requireBackupBeforeWrite ?? true)
                && plan.outsideDefault == (policy.filePolicy?.outsideWorkspaceDefault ?? "deny")
                && plan.developerMode == policy.developerMode
                && (policy.macControlPolicy?.shellAllowed ?? false) == plan.developerMode
                && (policy.macControlPolicy?.systemControlAllowed ?? false) == plan.developerMode
        }
    }

    public func save(
        dataRoot: URL,
        fullMacConfirmed: Bool,
        guardedByLockedPolicy: (@Sendable ([String: JSONValue]) throws -> Void)? = nil
    ) async throws -> TrustPolicy {
        let plan = plan
        guard !plan.requiresFullMacConfirmation || fullMacConfirmed else {
            throw TrustCenterError.invalidRequest
        }
        let existing = try await SwiftNativeTrustCenter(dataRoot: dataRoot).getTrust()
        let destructive = plan.agentAccessMode == "full" && plan.developerMode
        let remoteAllowed: Bool
        switch plan.agentAccessMode {
        case "read_only": remoteAllowed = false
        case "full": remoteAllowed = true
        default: remoteAllowed = existing.macControlPolicy?.remoteFromIosAllowed ?? false
        }
        var body: [String: Any] = [
            "permissionLevel": plan.permissionLevel,
            "autonomyDefault": plan.autonomyDefault,
            "developerMode": plan.developerMode,
            "filePolicy": [
                "requireBackupBeforeWrite": plan.requireBackups,
                "outsideWorkspaceDefault": plan.outsideDefault,
            ],
            "macControlPolicy": TrustPolicyActions.macControlPolicyForAccessMode(
                plan.agentAccessMode, remoteFromIosAllowed: remoteAllowed, developerMode: destructive
            ),
        ]
        if let enablesAutonomy = plan.enablesAutonomy { body["enableAutonomy"] = enablesAutonomy }
        return try await TrustPolicyToolWriter.applyTrustPolicyPatch(
            body: body, dataRoot: dataRoot, guardedByLockedPolicy: guardedByLockedPolicy
        )
    }

    public var plan: TrustPolicyPresetPlan {
        switch self {
        case .safe:
            TrustPolicyPresetPlan(
                agentAccessMode: "read_only", permissionLevel: "strict",
                autonomyDefault: "supervised", requireBackups: true,
                outsideDefault: "deny", developerMode: false,
                commit: .accessModeOnly, requiresFullMacConfirmation: false,
                enablesAutonomy: false
            )
        case .workMode:
            TrustPolicyPresetPlan(
                agentAccessMode: "workspace", permissionLevel: "balanced",
                autonomyDefault: "workspace_autonomous", requireBackups: true,
                outsideDefault: "deny", developerMode: false,
                commit: .accessModeOnly, requiresFullMacConfirmation: false
            )
        case .builder:
            TrustPolicyPresetPlan(
                agentAccessMode: "workspace", permissionLevel: "balanced",
                autonomyDefault: "workspace_autonomous", requireBackups: true,
                outsideDefault: "ask", developerMode: false,
                commit: .accessModeThenTrustPolicy, requiresFullMacConfirmation: false
            )
        case .fullMac:
            TrustPolicyPresetPlan(
                agentAccessMode: "full", permissionLevel: "full_mac_os",
                autonomyDefault: "workspace_autonomous", requireBackups: true,
                outsideDefault: "allow", developerMode: true,
                commit: .accessModeOnly, requiresFullMacConfirmation: true,
                enablesAutonomy: true
            )
        }
    }
}
