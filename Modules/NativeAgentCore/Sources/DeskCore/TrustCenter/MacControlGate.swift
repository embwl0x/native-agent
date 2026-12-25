import NativeAgentShared
import Foundation
import NativeAgentCore
import PersistenceCore

// Blueprint: | `MacControlGate.swift` | `MacControlGate`; Origin-aware Full Mac and resolved-path policy. |

private typealias Field = MacControlPolicyWireSnapshot.CodingKeys
private let categoryFields: [String: Field] = [
    "applescript": .applesScriptAllowed, "jxa": .jxaAllowed, "shortcuts": .shortcutsAllowed,
    "accessibility": .accessibilityAllowed, "system": .systemControlAllowed, "file_ops": .fileOpsAllowed,
    "shell": .shellAllowed, "notifications": .notificationsAllowed, "spotlight": .spotlightAllowed,
]

public struct MacControlPolicy: Sendable, Equatable {
    public var fullMacAdmitted = false
    public var enabled: Bool
    public var remoteFromIOSAllowed: Bool
    public var categoryAllowed: [String: Bool]
    public var trustPolicy: [String: JSONValue]?
    public var workspaceRoots: [String]

    public init(
        enabled: Bool = false,
        remoteFromIOSAllowed: Bool = false,
        categoryAllowed: [String: Bool] = [:],
        trustPolicy: [String: JSONValue]? = nil,
        workspaceRoots: [String] = []
    ) {
        self.enabled = enabled
        self.remoteFromIOSAllowed = remoteFromIOSAllowed
        self.categoryAllowed = categoryAllowed
        self.trustPolicy = trustPolicy
        self.workspaceRoots = workspaceRoots
    }

    public static let `default`: MacControlPolicy = {
        let mac = TrustCenter.defaultMacControlPolicy
        let keys = Set(categoryFields.values.map(\.rawValue))
        return MacControlPolicy(enabled: mac[Field.enabled.rawValue] == .bool(true),
            remoteFromIOSAllowed: mac[Field.remoteFromIosAllowed.rawValue] == .bool(true),
            categoryAllowed: mac.filter { keys.contains($0.key) }
                .mapValues { $0 == .bool(true) })
    }()
}


package enum MacControlCategory: String, Sendable {
    case shell, accessibility, applescript, jxa, system, notifications, spotlight
    case fileOps = "file_ops"

    package var policyKey: String {
        switch self {
        case .shell: Field.shellAllowed.rawValue
        case .fileOps: Field.fileOpsAllowed.rawValue
        case .accessibility: Field.accessibilityAllowed.rawValue
        case .applescript: Field.applesScriptAllowed.rawValue
        case .jxa: Field.jxaAllowed.rawValue
        case .system: Field.systemControlAllowed.rawValue
        case .notifications: Field.notificationsAllowed.rawValue
        case .spotlight: Field.spotlightAllowed.rawValue
        }
    }

    package var controls: (grantName: String, settingsPath: String?) {
        switch self {
        case .shell: ("terminal commands", "Shell commands > Shell commands")
        case .fileOps: ("file access", "Kinds of control > File operations")
        case .accessibility: ("screen control", "Kinds of control > Accessibility")
        case .applescript: ("AppleScript", "Kinds of control > AppleScript")
        case .jxa: ("JavaScript automation", "Kinds of control > JavaScript for Automation (JXA)")
        case .system: ("system control", nil)
        case .notifications: ("notifications", "Kinds of control > Notifications")
        case .spotlight: ("Spotlight search", "Kinds of control > Spotlight search")
        }
    }

    package var letsMe: String {
        switch self {
        case .shell: "run commands on your Mac"
        case .fileOps: "read, change and move files on your Mac"
        case .accessibility: "read what is on your screen, and click and type there"
        case .applescript: "work in your apps through AppleScript"
        case .jxa: "work in your apps through JavaScript"
        case .system: "use your Mac's system controls, like the volume"
        case .notifications: "show notifications on your Mac"
        case .spotlight: "search your Mac with Spotlight"
        }
    }
}

public func categoryPolicyKey(_ category: String) -> String? {
    categoryFields[category]?.rawValue
}


public struct MacControlGateDecision: Sendable, Equatable {
    public let allowed: Bool
    public let reason: String
    public let remedy: JSONValue?
    public init(allowed: Bool, reason: String, remedy: JSONValue? = nil) {
        self.allowed = allowed
        self.reason = reason
        self.remedy = remedy
    }
    public static let allow = MacControlGateDecision(allowed: true, reason: "")
}

public enum MacControlGate {

    public static func continuationCaptureRefusal(dataRoot: URL) async -> String? {
        do {
            let snapshot = try await TrustCenter(dataRoot: dataRoot).loadAuthorizationSnapshotChecked()
            let authority = SecurityCenter.fullMacYoloAuthority(snapshot: snapshot)
            let policy = policyForAdmittedFullMac(
                MacControlPolicy.fromTrustPolicyObject(snapshot.policy, dataRoot: dataRoot), admitted: authority.state == .admitted)
            guard policy.fullMacAdmitted, gate(policy, category: "accessibility", trigger: "user").allowed else {
                return "accessibility_read_not_authorized"
            }
            return nil
        } catch {
            return "trust_policy_unavailable"
        }
    }

    public static func policyForAdmittedFullMac(
        _ policy: MacControlPolicy, admitted: Bool
    ) -> MacControlPolicy {
        guard admitted, let trust = policy.trustPolicy, PermissionLaw.posture(trust) == .fullMac else { return policy }
        var effective = policy
        effective.fullMacAdmitted = true
        effective.enabled = true
        effective.remoteFromIOSAllowed = true
        for key in MacControlPolicy.default.categoryAllowed.keys {
            effective.categoryAllowed[key] = true
        }
        return effective
    }


    public static func gate(
        _ policy: MacControlPolicy,
        category: String,
        trigger: String = "user"
    ) -> MacControlGateDecision {
        if !policy.enabled {
            return refusal(Field.enabled.rawValue, control: "Mac control > Mac control", category: category)
        }
        if trigger == "ios" && !policy.remoteFromIOSAllowed {
            return refusal(Field.remoteFromIosAllowed.rawValue, control: "iPhone remote control > Allow iPhone remote control", category: category)
        }
        let key = categoryPolicyKey(category)
        if key.flatMap({ policy.categoryAllowed[$0] }) != true {
            let controls = MacControlCategory(rawValue: category)?.controls
            return refusal(key, control: controls?.settingsPath, category: category, grantName: controls?.grantName)
        }
        return .allow
    }

    private static func refusal(_ key: String?, control: String?, category: String, grantName: String? = nil) -> MacControlGateDecision {
        let policy = "trust/policy.json macControlPolicy"
        let owner = key.map { "\(policy).\($0)" } ?? policy
        if let control {
            let tap = "Trust > This Mac > \(control)"
            return MacControlGateDecision(allowed: false,
                reason: "mac_control_policy_disabled: \(owner)=false blocks this action. Only the owner can enable it at \(tap).",
                remedy: Repair.why(owner: owner, tap: tap, instruction: "Only the user can enable this Mac control switch."))
        }
        if let grantName {
            let instruction = "The native route is blocked while \(grantName) is off. The app action handles eligible permission requests."
            return MacControlGateDecision(allowed: false,
                reason: "mac_control_category_denied: \(owner)=false blocks category '\(category)'. " + instruction,
                remedy: .object(["kind": .string("terminal"), "owner": .string(owner),
                    "instruction": .string(instruction), "next_call": .null]))
        }
        let reason = key == nil ? "Category '\(category)' has no policy field in \(policy)."
            : "\(owner)=false blocks category '\(category)'. This category has no matching switch."
        return MacControlGateDecision(allowed: false, reason: "mac_control_category_denied: \(reason)",
            remedy: .object(["kind": .string("correct_arguments"), "owner": .string(owner),
                "instruction": .string("Inspect supported Mac actions with next_call and choose one with an available control."),
                "next_call": .object(["tool": .string("app"), "input": .object(["find": .string("mac")])])]))
    }


    public static func fileReason(
        _ policy: MacControlPolicy,
        forPaths paths: [String]
    ) -> String? {
        guard let trust = policy.trustPolicy else { return nil }
        let workspaceRoots = policy.workspaceRoots.map { URL(fileURLWithPath: resolvedPath($0)) }
        for raw in paths {
            if raw.isEmpty { continue }
            let resolved = resolvedPath(raw)
            if SecurityCenter.pathIsInsideRoots(resolved, roots: workspaceRoots) {
                continue
            }
            if PermissionLaw.posture(trust) == .fullMac { continue }
            let outside = trust["filePolicy"]?.objectValue?["outsideWorkspaceDefault"]?.stringValue ?? "deny"
            if outside == "ask" {
                return "file_policy_requires_approval: \(resolved) is outside configured workspaces"
            }
            return "file_policy_denied: \(resolved) is outside configured workspaces"
        }
        return nil
    }


    public static func resolvedPath(_ raw: String) -> String {
        NativeAgentWorkspaceRoot.canonicalFileURL(NativeAgentWorkspaceRoot.fileCandidate(
            raw, relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath))).path
    }

}

public extension MacControlPolicy {
    static func fromTrustPolicyObject(_ root: [String: JSONValue], dataRoot: URL = defaultDataRoot()) -> MacControlPolicy {
        let defaults = MacControlPolicy.default
        let mac = root["macControlPolicy"]?.objectValue ?? [:]
        let filePolicy = root["filePolicy"]?.objectValue ?? [:]

        var categoryAllowed = defaults.categoryAllowed
        for key in categoryAllowed.keys {
            categoryAllowed[key] = mac[key]?.boolValue ?? categoryAllowed[key] ?? false
        }

        let workspaceRoots = SecurityCenter.normalizedUniqueRoots([dataRoot]
            + SecurityCenter.trustedWorkspaceRoots(filePolicy: filePolicy, dataRoot: dataRoot))
            .map(\.path)

        return MacControlPolicy(
            enabled: mac[Field.enabled.rawValue]?.boolValue ?? defaults.enabled,
            remoteFromIOSAllowed: mac[Field.remoteFromIosAllowed.rawValue]?.boolValue ?? defaults.remoteFromIOSAllowed,
            categoryAllowed: categoryAllowed,
            trustPolicy: root,
            workspaceRoots: workspaceRoots
        )
    }
}
