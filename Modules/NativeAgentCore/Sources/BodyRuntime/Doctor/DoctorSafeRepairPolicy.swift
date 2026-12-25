import Foundation
import NativeAgentShared
// Blueprint: | `DoctorSafeRepairPolicy.swift` | `DoctorSafeRepairPolicy` enum; `checkIDs` |

public enum DoctorRepairScope: Sendable {
    case automatic
    case onboarding
    case button
}

public enum DoctorSafeRepairPolicy {
    public static let oauthRefreshInstruction = "Press Repair in Diagnostics → Checks to refresh expired OAuth access through each credential owner."

    static func allowsCoreRepair(_ id: String, scope: DoctorRepairScope) -> Bool {
        switch scope {
        case .automatic:
            ["icloud_bridge_state", "oauth_token_expiry", "coreml_embedder"].contains(id)
        case .onboarding: ["icloud_bridge_state", "oauth_token_expiry"].contains(id)
        case .button: true
        }
    }

    private static let coreHandlerIDs = Set(DoctorChecks.defaultChecks.compactMap {
        $0 is any RepairingDoctorCheck ? $0.id : nil
    })

    public static func checkIDs(
        for checks: [CheckResult], executableLiveIDs: Set<String> = [],
        scope: DoctorRepairScope = .button
    ) -> [String] {
        var seen = Set<String>()
        return checks.compactMap { check in
            let liveRepair = executableLiveIDs.contains(check.id)
                || (check.id.hasPrefix("live.") && check.repair_available == true)
            let coreRepair = coreHandlerIDs.contains(check.id) && check.repair_available == true
            let scopeAllowsRepair = switch scope {
            case .automatic, .onboarding:
                allowsCoreRepair(check.id, scope: scope)
                    || (executableLiveIDs.contains(check.id)
                        && ((scope == .automatic && check.automaticRepairEligible != false)
                            || check.id == "live.embedding_download"))
            case .button: true
            }
            guard isAdverse(check.status) || (check.id == "oauth_token_expiry" && coreRepair),
                  liveRepair || coreRepair,
                  scopeAllowsRepair else { return nil }
            let id = check.id.trimmingCharacters(in: .whitespacesAndNewlines)
            return !id.isEmpty && seen.insert(id).inserted ? id : nil
        }
    }

    public static func executableCoreIDs(for checks: [CheckResult]) -> Set<String> {
        Set(checkIDs(for: checks)).intersection(coreHandlerIDs)
    }

    public static func isUserAsk(_ check: CheckResult) -> Bool {
        isAdverse(check.status) && check.ask != nil
    }

    public static func isAdverse(_ status: String) -> Bool {
        ["warning", "failing"].contains(DoctorPlainCopy.bucket(for: TextNormalization.trimmedLowercasedOrEmpty(status)))
    }
}
