import Foundation
import MindCore
import DeskCore
// Blueprint: | `NativeAgentEngine+ResidentRefresh.swift` | `NativeAgentEngine`; Defer mind/context reload until admitted turns settle |


public extension NativeAgentEngine {
    @MainActor
    func bindResidentPresentation(
        publishWorkStatus: @escaping @MainActor () async -> Void,
        memoryProposalsChanged: @escaping @MainActor () -> Void
    ) {
        Task { [desk] in
            await EngineFaceProjection.watch(read: { desk.page.id }) { _ in
                await publishWorkStatus()
            }
        }
        turns.activityDidChange = {
            guard #available(macOS 27, *) else { return }
            Task { await publishWorkStatus() }
        }
        macIntegration.observePermissionChanges()
        trust.policyDidChange = { [macIntegration] in
            Task { await macIntegration.refresh() }
        }
        memory.proposalsDidChange = memoryProposalsChanged
    }

    var onboarding: OnboardingClient {
        hasBody ? OnboardingClient() : OnboardingClient(
            personaRoot: PersonaRootResolver.resolveIsolated(dataRoot: dataRoot), dataRoot: dataRoot
        )
    }

    @MainActor
    func completeOnboarding(
        payload: OnboardingCompletePayload, resident: NativeAgentEngine
    ) async throws -> OnboardingCompleteResult {
        let result = try await onboarding.completeOnboarding(payload: payload)
        if result.ok { await resident.refreshResidentMindAfterOnboardingTransition() }
        return result
    }

    @MainActor
    func resumePendingOnboarding(resident: NativeAgentEngine) async throws -> OnboardingCompleteResult {
        let result = try await onboarding.resumePendingOnboarding()
        if result.ok { await resident.refreshResidentMindAfterOnboardingTransition() }
        return result
    }

    @MainActor
    func repairOnboardingProfile(
        payload: OnboardingCompletePayload,
        publishVerdict: @escaping @Sendable (OnboardingStartResult) async -> Void,
        publishProfile: @escaping @MainActor @Sendable () async -> Void, resident: NativeAgentEngine
    ) async throws -> OnboardingCompleteResult {
        let response = try await onboarding.repairProfile(payload: payload, publishVerdict: publishVerdict)
        if response.ok {
            await refreshResidentMindAfterProfileRepair(
                publishProfile: publishProfile,
                refreshMind: { await resident.refreshResidentMindAfterOnboardingTransition() }
            )
        }
        return response
    }

    @MainActor
    func resetOnboarding(confirm: Bool, resident: NativeAgentEngine) async throws -> OnboardingResetResult {
        let onboarding = self.onboarding
        guard confirm else { return try await onboarding.resetOnboarding(confirm: false) }
        guard let mind = resident.mind else { return try await onboarding.resetOnboarding(confirm: true) }
        let result = try await mind.reset { try await onboarding.resetOnboarding(confirm: true) }
        await resident.contextFlow.reloadConfiguration()
        return result
    }

    @MainActor
    func refreshResidentMindAfterProfileRepair(
        publishProfile: @escaping @MainActor @Sendable () async -> Void,
        refreshMind: @escaping @MainActor @Sendable () async -> Void
    ) async {
        await TurnAdmission.shared.refreshResidentWhenIdle(dataRoot: dataRoot) {
            await publishProfile()
            await refreshMind()
        }
    }

    @MainActor
    func refreshResidentMindAfterOnboardingTransition() async {
        async let contextFlow: Void = self.contextFlow.reloadConfiguration()
        async let mind: Void? = self.mind?.reconcile()
        _ = await (contextFlow, mind)
    }
}
