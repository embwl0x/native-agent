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
        let agentName = payload.agentName.trimmingCharacters(in: .whitespacesAndNewlines)
        let userName = payload.userName.trimmingCharacters(in: .whitespacesAndNewlines)
        let personaType = payload.personaType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let refusal = Self.nameRefusal(agent: agentName, user: userName) { return refusal }
        if !PersonaTemplates.validTypes.contains(personaType) {
            return OnboardingCompleteResult(ok: false, error: "invalid_persona_type")
        }
        return try await DurableFiles.withFileLock(transactionManifestPath) {
            if let refusal = try profileRepairRefusalLocked() {
                return refusal
            }
            try await reconcilePendingResetLocked()
            if let refusal = try profileRepairRefusalLocked() {
                return refusal
            }
            return try await DurableFiles.withFileLock(profileJSONPath) {
                guard !FileManager.default.fileExists(atPath: profileJSONPath.path) else {
                    return OnboardingCompleteResult(
                        ok: false,
                        error: "profile_already_present",
                        detail: "profile.json is present; repair never overwrites existing bytes."
                    )
                }
                let plan = try Self.makeProfileUpdatePlan(
                    profilePath: profileJSONPath,
                    agentName: agentName,
                    personaType: personaType,
                    userName: userName
                )
                let intent = OnboardingTargetIntent(
                    role: "profile",
                    content: plan.content,
                    sha256: SHA256Hex.of(Data(plan.content.utf8)),
                    baseSHA256: plan.baseSHA256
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
    private func profileRepairRefusalLocked() throws -> OnboardingCompleteResult? {
        if try Self.loadTransactionIfPresent(
            at: transactionManifestPath,
            personaRoot: personaRoot,
            profilePath: profileJSONPath
        ) != nil {
            return OnboardingCompleteResult(
                ok: false,
                error: "onboarding_in_progress",
                detail: "An interrupted onboarding transaction already owns profile.json. Resume it instead of repairing."
            )
        }
        let fm = FileManager.default
        guard try NativeAgentPublicSafety.checkedOnboardingCompletion(dataRoot: dataRoot) else {
            return OnboardingCompleteResult(
                ok: false,
                error: "profile_repair_not_required",
                detail: "No completed onboarding was found on this Mac, so there is no profile to repair."
            )
        }
        guard !fm.fileExists(atPath: profileJSONPath.path) else {
            return OnboardingCompleteResult(
                ok: false,
                error: "profile_already_present",
                detail: "profile.json is present; repair never overwrites existing bytes."
            )
        }
        return nil
    }
}
