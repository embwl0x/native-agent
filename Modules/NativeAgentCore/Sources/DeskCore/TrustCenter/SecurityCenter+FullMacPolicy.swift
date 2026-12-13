import NativeAgentShared
import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `SecurityCenter+FullMacPolicy.swift` | Origin-aware Full Mac admission and driven-agent launch permission |

extension SecurityCenter {
    static func fullMacActive(policy: [String: JSONValue]) -> Bool {
        PermissionLaw.posture(policy) == .fullMac
    }

    public func fullMacYoloAuthority(
        origin: SecurityOriginContext,
        snapshot: TrustPolicyAuthorizationSnapshot? = nil,
        turn: Turn?
    ) async -> FullMacYoloAuthorityAssessment {
        do {
            let checkedSnapshot: TrustPolicyAuthorizationSnapshot
            if let snapshot {
                checkedSnapshot = snapshot
            } else {
                checkedSnapshot = try await trustCenter.loadAuthorizationSnapshotChecked()
            }
            let originAssessment = try await assessOrigin(origin, policy: checkedSnapshot.policy, turn: turn)
            return Self.fullMacYoloAuthority(
                originAssessment: originAssessment,
                snapshot: checkedSnapshot
            )
        } catch {
            return FullMacYoloAuthorityAssessment(
                state: .unavailable,
                reason: "saved trust policy is unavailable: \(error.localizedDescription)"
            )
        }
    }

    public func drivenAgentLaunchPermission(
        origin: SecurityOriginContext,
        turn: Turn?
    ) async -> DrivenAgentLaunchPermission {
        let authority = await fullMacYoloAuthority(origin: origin, turn: turn)
        switch authority.state {
        case .admitted: return .fullMac
        case .inactive, .untrustedOrigin: return .restricted
        case .explicitlyBlocked, .unavailable: return .denied(reason: authority.reason)
        }
    }

    static func fullMacYoloAuthority(
        originAssessment: OriginAssessment,
        snapshot: TrustPolicyAuthorizationSnapshot
    ) -> FullMacYoloAuthorityAssessment {
        if let paused = PermissionLaw.workRefusal(policy: snapshot.policy, for: .effectAuthority) {
            return FullMacYoloAuthorityAssessment(state: .explicitlyBlocked, reason: paused.detail)
        }
        guard Self.fullMacActive(policy: snapshot.policy) else {
            return FullMacYoloAuthorityAssessment(
                state: .inactive,
                reason: "Full Mac is not turned on"
            )
        }
        if originAssessment.isRemote, !originAssessment.trusted {
            return FullMacYoloAuthorityAssessment(
                state: .untrustedOrigin,
                reason: originAssessment.reason
            )
        }
        return FullMacYoloAuthorityAssessment(
            state: .admitted,
            reason: originAssessment.reason
        )
    }

    public nonisolated static func fullMacYoloAuthority(
        snapshot: TrustPolicyAuthorizationSnapshot
    ) -> FullMacYoloAuthorityAssessment {
        return fullMacYoloAuthority(
            originAssessment: OriginAssessment(
                trusted: true,
                reason: "local app surface",
                isRemote: false
            ),
            snapshot: snapshot
        )
    }
}
