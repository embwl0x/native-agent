import SenseCore
import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
// Blueprint: | `UnattendedWork.swift` | Read checked Trust for unattended work; report admission from `PermissionLaw` |

public enum UnattendedWork {
    public static func allowed(dataRoot: URL) async -> Bool {
        await refusal(dataRoot: dataRoot) == nil
    }

    public static func refusal(dataRoot: URL) async -> JSONValue? {
        await checkedRefusal(dataRoot: dataRoot)?.receipt
    }

    static func checkedRefusal(dataRoot: URL, userAuthorizedRecovery: Bool = false) async -> (receipt: JSONValue, keepCausalOffer: Bool)? {
        do {
            let snapshot = try TrustCenter(dataRoot: dataRoot).loadAuthorizationSnapshotChecked()
            let work = PermissionLaw.Work.unattended(userAuthorizedRecovery: userAuthorizedRecovery)
            guard let refusal = PermissionLaw.workRefusal(policy: snapshot.policy, for: work) else { return nil }
            return (.object(["status": .string("refused"), "reason": .string(refusal.reason),
                "checker": .string("unattended_work"), "effects": .string("none"),
                "detail": .string(refusal.detail), "remedy": refusal.remedy]), refusal.keepCausalOffer)
        } catch {
            let failure = error as? ToolFailureError ?? TrustCenter.policyUnavailable(error.localizedDescription)
            var evidence = failure.failureEvidence(defaultCode: "trust_policy_unavailable")
            evidence["checker"] = .string("unattended_work")
            evidence["detail"] = .string(error.localizedDescription)
            return (.object(evidence), false)
        }
    }
}
