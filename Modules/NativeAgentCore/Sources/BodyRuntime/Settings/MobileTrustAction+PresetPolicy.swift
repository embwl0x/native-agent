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
        fullMacConfirmed: Bool, expecting: [String: JSONValue]? = nil,
        guardedByLockedPolicy: (@Sendable ([String: JSONValue]) throws -> Void)? = nil
    ) async throws -> TrustCenter.PolicyWrite {
        guard !plan.requiresFullMacConfirmation || fullMacConfirmed else {
            throw TrustCenterError.invalidRequest
        }
        return try await TrustCenter(dataRoot: dataRoot).writeSetting(
            policyPatch, expecting: expecting, guardedByLockedPolicy: guardedByLockedPolicy)
    }

    var policyPatch: [String: JSONValue] { patch.mapValues { JSONValue(fromFoundation: $0) } }

    var patch: [String: Any] {
        let plan = plan, full = plan.agentAccessMode == "full"
        var mac = TrustPolicyActions.macControlPolicyForAccessMode(
            plan.agentAccessMode, remoteFromIosAllowed: full, developerMode: full && plan.developerMode)
        if plan.agentAccessMode == "workspace" {
            mac.removeValue(forKey: MacControlPolicyWireSnapshot.CodingKeys.remoteFromIosAllowed.rawValue)
        }
        var body: [String: Any] = [
            "permissionLevel": plan.permissionLevel,
            "autonomyDefault": plan.autonomyDefault,
            "developerMode": plan.developerMode,
            "filePolicy": [
                "requireBackupBeforeWrite": plan.requireBackups,
                "outsideWorkspaceDefault": plan.outsideDefault,
            ],
            "macControlPolicy": mac,
        ]
        if let enablesAutonomy = plan.enablesAutonomy { body["enableAutonomy"] = enablesAutonomy }
        return body
    }

    public var plan: TrustPolicyPresetPlan {
        switch self {
        case .safe:
            TrustPolicyPresetPlan(
                agentAccessMode: "read_only", permissionLevel: "strict",
                autonomyDefault: "supervised", requireBackups: true,
                outsideDefault: "deny", developerMode: false,
                refreshAllAfterApply: false, requiresFullMacConfirmation: false,
                enablesAutonomy: false
            )
        case .workMode:
            TrustPolicyPresetPlan(
                agentAccessMode: "workspace", permissionLevel: "balanced",
                autonomyDefault: "workspace_autonomous", requireBackups: true,
                outsideDefault: "deny", developerMode: false,
                refreshAllAfterApply: false, requiresFullMacConfirmation: false
            )
        case .builder:
            TrustPolicyPresetPlan(
                agentAccessMode: "workspace", permissionLevel: "balanced",
                autonomyDefault: "workspace_autonomous", requireBackups: true,
                outsideDefault: "ask", developerMode: false,
                refreshAllAfterApply: true, requiresFullMacConfirmation: false
            )
        case .fullMac:
            TrustPolicyPresetPlan(
                agentAccessMode: "full", permissionLevel: "full_mac_os",
                autonomyDefault: "workspace_autonomous", requireBackups: true,
                outsideDefault: "allow", developerMode: true,
                refreshAllAfterApply: false, requiresFullMacConfirmation: true,
                enablesAutonomy: true
            )
        }
    }
}
