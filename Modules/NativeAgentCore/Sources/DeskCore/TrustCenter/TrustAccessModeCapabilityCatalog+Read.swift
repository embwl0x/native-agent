import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `TrustAccessModeCapabilityCatalog+Read.swift` | Effective grants preserve saved restricted settings. |

extension TrustAccessModeCapabilityCatalog {
    public enum FileChangeState {
        case unavailable, supervised, appData, workspace, fullMac
    }

    public static func fileChangeState(_ policy: TrustPolicy, accessMode: String) -> FileChangeState {
        let posture = posture(policy)
        if posture == .readOnly || normalizedMode(accessMode) == "read_only" {
            return .unavailable
        }
        if posture == .fullMac { return .fullMac }
        switch policy.autonomyDefault {
        case "workspace_autonomous": return .workspace
        case "app_data_autonomous": return .appData
        default: return .supervised
        }
    }

    public static func effectiveMacControlPolicy(_ policy: TrustPolicy) -> MacControlPolicyWireSnapshot? {
        guard fullMacGrantIsActive(policy) else { return policy.macControlPolicy }
        let root: [String: JSONValue] = [
            "permissionLevel": .string(policy.permissionLevel),
            "filePolicy": .object(["outsideWorkspaceDefault": .string(policy.filePolicy?.outsideWorkspaceDefault ?? "")]),
            "macControlPolicy": .object((policy.macControlPolicy ?? MacControlPolicyWireSnapshot()).wireValue
                .mapValues { JSONValue(fromFoundation: $0) }),
        ]
        let effective = MacControlGate.policyForAdmittedFullMac(.fromTrustPolicyObject(root), admitted: true)
        typealias Field = MacControlPolicyWireSnapshot.CodingKeys
        return MacControlPolicyWireSnapshot(
            enabled: effective.enabled,
            applesScriptAllowed: effective.categoryAllowed[Field.applesScriptAllowed.rawValue] == true,
            jxaAllowed: effective.categoryAllowed[Field.jxaAllowed.rawValue] == true,
            shortcutsAllowed: effective.categoryAllowed[Field.shortcutsAllowed.rawValue] == true,
            accessibilityAllowed: effective.categoryAllowed[Field.accessibilityAllowed.rawValue] == true,
            systemControlAllowed: effective.categoryAllowed[Field.systemControlAllowed.rawValue] == true,
            fileOpsAllowed: effective.categoryAllowed[Field.fileOpsAllowed.rawValue] == true,
            shellAllowed: effective.categoryAllowed[Field.shellAllowed.rawValue] == true,
            notificationsAllowed: effective.categoryAllowed[Field.notificationsAllowed.rawValue] == true,
            spotlightAllowed: effective.categoryAllowed[Field.spotlightAllowed.rawValue] == true,
            approvalRequiredFor: [],
            remoteFromIosAllowed: effective.remoteFromIOSAllowed)
    }

    public static func grantedMacCategories(_ mac: MacControlPolicyWireSnapshot) -> [String] {
        [
            ("Notifications", mac.notificationsAllowed),
            ("Spotlight search", mac.spotlightAllowed),
            ("Shortcuts", mac.shortcutsAllowed),
            ("App automation", mac.applesScriptAllowed || mac.jxaAllowed),
            ("Clicking and typing", mac.accessibilityAllowed),
            ("Files anywhere on this Mac", mac.fileOpsAllowed),
            ("System settings", mac.systemControlAllowed),
            ("Terminal commands", mac.shellAllowed),
        ].compactMap { $0.1 ? $0.0 : nil }
    }

    public static func agentAccessMode(from policy: TrustPolicy) -> String {
        switch posture(policy) {
        case .fullMac: return "full"
        case .readOnly: return "read_only"
        case .work: break
        }
        if policy.autonomyDefault == "workspace_autonomous" {
            return "workspace"
        }
        if macControlPolicyNeedsWorkspace(policy.macControlPolicy) {
            return "workspace"
        }
        return "auto"
    }

    public static func fullMacGrantIsActive(_ policy: TrustPolicy) -> Bool {
        posture(policy) == .fullMac
    }

    public static func posture(_ policy: TrustPolicy) -> PermissionPosture {
        PermissionLaw.posture(permissionLevel: policy.permissionLevel,
                              outsideWorkspaceDefault: policy.filePolicy?.outsideWorkspaceDefault ?? "")
    }

    private static func macControlPolicyNeedsWorkspace(_ policy: MacControlPolicyWireSnapshot?) -> Bool {
        guard let policy, policy.enabled else { return false }
        return policy.applesScriptAllowed
            || policy.jxaAllowed
            || policy.shortcutsAllowed
            || policy.accessibilityAllowed
            || policy.systemControlAllowed
            || policy.fileOpsAllowed
            || policy.shellAllowed
            || policy.notificationsAllowed
            || policy.spotlightAllowed
            || policy.remoteFromIosAllowed
    }

}
