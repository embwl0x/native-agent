import Foundation
import NativeAgentShared
import Observation
import NativeAgentCore
import PersistenceCore
import DeskCore
// Blueprint: | `OnboardingClient+ProfileRepair.swift` | Missing-only profile repair under completion and profile locks; completed persona bytes stay intact |
extension OnboardingClient {
    @concurrent public func repairProfile(
        payload: OnboardingCompletePayload, publishVerdict: @escaping @Sendable (OnboardingStartResult) async -> Void
    ) async throws -> OnboardingCompleteResult {
        let (agentName, userName, personaType) = payload.identity
        if let refusal = Self.identityRefusal(agent: agentName, user: userName, personaType: personaType) { return refusal }
        return try await DurableFiles.withFileLock(transactionManifestPath) {
            if let refusal = try profileRepairRefusalLocked() { return refusal }
            return try await DurableFiles.withFileLock(profileJSONPath) {
                guard try !NativeAgentPublicSafety.onboardingEntryExists(at: profileJSONPath) else { return Self.profilePresent }
                let plan = try Self.makeProfileUpdatePlan(
                    profilePath: profileJSONPath,
                    agentName: agentName,
                    personaType: personaType,
                    userName: userName
                )
                guard plan.baseSHA256 == nil else { return Self.profilePresent }
                let intent = OnboardingTargetIntent(
                    role: "profile",
                    content: plan.content,
                    sha256: SHA256Hex.of(Data(plan.content.utf8)),
                    baseSHA256: nil
                )
                try Self.ensureCommitted(intent, to: profileJSONPath)
                await publishVerdict(.init(hasExisting: true, currentPersonaName: agentName, abilityOverview: Self.abilityOverview))
                return OnboardingCompleteResult(
                    ok: true,
                    agentName: agentName,
                    personaType: personaType,
                    userName: userName
                )
            }
        }
    }
    private static let profilePresent = OnboardingCompleteResult(
        ok: false,
        error: "profile_already_present",
        detail: "I found a saved profile and left it unchanged."
    )
    private func profileRepairRefusalLocked() throws -> OnboardingCompleteResult? {
        if try Self.loadTransactionIfPresent(at: transactionManifestPath, profilePath: profileJSONPath) != nil {
            return OnboardingCompleteResult(
                ok: false,
                error: "onboarding_in_progress",
                detail: "I found an unfinished setup with names already saved."
            )
        }
        guard try NativeAgentPublicSafety.checkedOnboardingCompletion(dataRoot: dataRoot) else {
            return OnboardingCompleteResult(
                ok: false,
                error: "profile_repair_not_required",
                detail: "I can’t restore our names until setup is complete."
            )
        }
        return nil
    }
}
