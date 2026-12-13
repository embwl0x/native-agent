import NativeAgentShared
import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
// Blueprint: | `MacControlActionRoutes+PlatformPolicy.swift` | checked Trust policy provider |

public struct TrustCenterMacControlPolicyProvider: MacControlPolicyProvider {
    let dataRoot: URL
    private let admittedPolicy: MacControlPolicy?
    let operatorOrigin: SecurityOriginContext?

    public init(dataRoot: URL = PersistenceCore.defaultDataRoot(), operatorOrigin: SecurityOriginContext? = nil) {
        self.dataRoot = dataRoot
        self.operatorOrigin = operatorOrigin
        self.admittedPolicy = nil
    }

    public init(admittedPolicy: MacControlPolicy, dataRoot: URL) {
        self.dataRoot = dataRoot
        self.operatorOrigin = nil
        self.admittedPolicy = admittedPolicy
    }

    public func currentPolicy(turn: Turn) async throws -> MacControlPolicy {
        if let admittedPolicy { return admittedPolicy }
        let snapshot = try await TrustCenter(dataRoot: dataRoot).loadAuthorizationSnapshotChecked()
        let policy = MacControlPolicy.fromTrustPolicyObject(snapshot.policy, dataRoot: dataRoot)
        guard let operatorOrigin else { return policy }
        let authority = await SecurityCenter(dataRoot: dataRoot).fullMacYoloAuthority(
            origin: operatorOrigin, snapshot: snapshot, turn: turn
        )
        guard authority.state != .unavailable else { throw TrustCenter.policyUnavailable(authority.reason) }
        return MacControlGate.policyForAdmittedFullMac(policy, admitted: authority.admitted)
    }

    public func authorize(tool: String, input: [String: JSONValue], turn: Turn) async
        -> (level: PermissionLaw.Verdict, reason: String, remedy: JSONValue?)? {
        guard admittedPolicy == nil, operatorOrigin == nil else { return nil }
        do {
            let snapshot = try await TrustCenter(dataRoot: dataRoot).loadAuthorizationSnapshotChecked()
            if let paused = PermissionLaw.workRefusal(policy: snapshot.policy, for: .effectAuthority) {
                return (.blocked, paused.detail, paused.remedy)
            }
            let command: (level: PermissionLaw.Verdict, reason: String, remedy: JSONValue?)?
            if tool == "shell" || tool == "applescript" {
                let answer = try PermissionLaw.answer(tool: "shell", input: tool == "shell" ? input : nil,
                                                      policy: snapshot.policy, dataRoot: dataRoot, turn: turn)
                command = (answer.level, answer.reason, answer.remedy)
                if answer.level != .auto { return command }
            } else {
                command = nil
            }
            if input["trigger"] == .string("ios"), let category = macControlGateCategory(forAction: tool) {
                let policy = MacControlPolicy.fromTrustPolicyObject(snapshot.policy, dataRoot: dataRoot)
                let posture = PermissionLaw.posture(snapshot.policy)
                let decision = MacControlGate.gate(policy, category: category, trigger: "ios")
                if !decision.allowed { return (.blocked, decision.reason, decision.remedy) }
                if Self.requiresFullMac(for: tool), posture != .fullMac {
                    return (.blocked, Self.fullMacInactive(for: tool), nil)
                }
            }
            return command
        } catch {
            return (.blocked, "trust/policy.json could not be read, so \(tool) cannot be judged: \(error.localizedDescription)", nil)
        }
    }

    static func requiresFullMac(for action: String) -> Bool {
        macControlAccessibilityReadActions.contains(action) || macControlClipboardActions.contains(action)
            || macControlDocumentReadActions.contains(action) || macControlAccessibilityInjectionActions.contains(action)
    }

    static func fullMacInactive(for action: String) -> String { "full_mac_inactive: \(action) requires Full Mac access enabled in Trust" }
}
