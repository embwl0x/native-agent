import Foundation
import MindCore
import DeskCore
// Blueprint: | `NativeAgentEngine+ResidentRefresh.swift` | `NativeAgentEngine`; Defer mind/context reload until admitted turns settle; the first look for other agents runs as setup completes |


public extension NativeAgentEngine {
    @MainActor
    func bindResidentPresentation(
        memoryProposalsChanged: @escaping @MainActor () -> Void
    ) {
        macIntegration.observePermissionChanges()
        trust.policyDidChange = { [macIntegration] in
            Task { await macIntegration.refresh() }
        }
        memory.proposalsDidChange = memoryProposalsChanged
    }

    var onboarding: OnboardingClient {
        hasBody ? OnboardingClient() : OnboardingClient(dataRoot: dataRoot)
    }

    @MainActor
    func completeOnboarding(
        payload: OnboardingCompletePayload, resident: NativeAgentEngine
    ) async throws -> OnboardingCompleteResult {
        let result = try await onboarding.completeOnboarding(payload: payload)
        if result.ok { await resident.settleIn() }
        return result
    }

    @MainActor
    func resumePendingOnboarding(resident: NativeAgentEngine) async throws -> OnboardingCompleteResult {
        let result = try await onboarding.resumePendingOnboarding()
        if result.ok { await resident.settleIn() }
        return result
    }

    @MainActor
    private func settleIn() async {
        await refreshResidentMindAfterOnboardingTransition()
        Task { [dataRoot] in _ = await AgentDiscoverySession.shared.candidates(refresh: true, probe: false, dataRoot: dataRoot) }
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
