import Foundation
import MindCore
import NativeAgentCore
import DeskCore
import PersistenceCore
import ProviderRouting
import MacNerves
import SenseCore
import NativeAgentShared
// Blueprint: | `NativeCognitionRuntime+Preferences.swift` | `NativeCognitionRuntime` preferences, checked configuration refresh and onboarding transitions |

extension NativeCognitionRuntime {
    public nonisolated static func resolveUserName(dataRoot: URL) throws -> String {
        let path = dataRoot
            .appendingPathComponent("memory", isDirectory: true)
            .appendingPathComponent("profile.json")
        return try KnowledgeGraphIndexer.profileNames(profileURL: path).user ?? ""
    }

    var backgroundThinkingEnabled: Bool {
        let configuration = Self.loadConfiguration(
            defaults: preferenceDefaults, environment: configurationEnvironment)
        return !isAdmissionClosed && configuration.enabled && configuration.backgroundMicrocyclesEnabled
    }

    public func refreshConfiguration() async {
        sourceWakes.canonDirty = true
        sourceWakes.horizonDirty = true
        if NativeAgentPublicSafety.hasCompletedOnboarding(dataRoot: dataRoot),
           preferenceDefaults.object(forKey: Self.enabledKey) == nil {
            let routing = ProviderRouter(dataRoot: dataRoot)
            if let snapshot = try? await routing.checkedRoutingSnapshot(),
               let providerID = snapshot.activeProviders["chat"],
               let provider = try? await routing.getProvider(id: providerID),
               provider.configured == true {
                Self.initializeMissingInnerLifePreferences(
                    dataRoot: dataRoot, defaults: preferenceDefaults
                )
                if usesLiveAppBody {
                    await contextFlow.reloadConfiguration()
                }
            }
        }
        var configuration = Self.loadConfiguration(
            defaults: preferenceDefaults,
            environment: configurationEnvironment
        )
        do {
            let routing = ProviderRouter(dataRoot: dataRoot)
            _ = try await routing.checkedRoutingSnapshot()
            providerRoutingFailure = nil
        } catch {
            configuration.reflectiveCallsEnabled = false
            providerRoutingFailure = "cognitive provider state unavailable: \(error.localizedDescription)"
        }
        await substrate.configure(configuration)
        if dataRoot.standardizedFileURL == PersistenceCore.defaultDataRoot().standardizedFileURL {
            await AdaptiveMemoryPromoter.shared.configureInterpretation(
                isIdle: { [weak self] in
                    guard let self else { return false }
                    return await !self.liveTurnInFlight
                },
                finish: { [weak self] context, momentID, parts in
                    await self?.foldTurnMoment(context, momentID: momentID, parts: parts) ?? false
                },
                door: livedMomentDoor()
            )
        }
        await substrate.setCaringRefusalRecorder { [weak self] session, turn, why in
            guard let self else { return }
            await self.caringReceiptLog.amendReceiptRefused(
                session: session,
                turn: turn,
                why: why,
                tendernessAfter: await self.organismKernel.snapshot().chemicalState.tenderness
            )
        }
        let organismConfiguration = Self.organismConfigurationForLaunch(
            dataRoot: dataRoot,
            defaults: preferenceDefaults
        )
        await organismKernel.configure(organismConfiguration)
        sourceWakes.clockDirty = true
        await somaticSignalBus.configure(organismConfiguration)
        await resumeAttentionIfEnabled()
    }

    private func resumeAttentionIfEnabled() async {
        guard backgroundThinkingEnabled else {
            _ = await drainAttentionAdmission()
            return
        }
        guard attention.opened, await substrate.hasRestoredAttention() else { return }
        await igniteReady(mode: "awake")
        await weighWaiting(mode: "awake")
    }

    public func setEnabled(_ enabled: Bool) async {
        preferenceDefaults.set(enabled, forKey: Self.enabledKey)
        await refreshConfiguration()
        if enabled { await bootstrap() }
        await resumeAttentionIfEnabled()
        publishRuntimeChange(reason: "configuration:enabled")
    }

    public func setCapsuleEnabled(_ enabled: Bool) async {
        preferenceDefaults.set(enabled, forKey: Self.capsuleKey)
        await refreshConfiguration()
        publishRuntimeChange(reason: "configuration:capsule")
    }

    public func setBackgroundEnabled(_ enabled: Bool) async {
        preferenceDefaults.set(enabled, forKey: Self.backgroundKey)
        await refreshConfiguration()
        publishRuntimeChange(reason: "configuration:background")
    }

    public func setReflectionEnabled(_ enabled: Bool) async {
        preferenceDefaults.set(enabled, forKey: Self.reflectionKey)
        await refreshConfiguration()
        publishRuntimeChange(reason: "configuration:reflection")
    }



    public func setReflectionBudget(_ budget: Int) async {
        preferenceDefaults.set(max(0, budget), forKey: Self.reflectionBudgetKey)
        await refreshConfiguration()
        publishRuntimeChange(reason: "configuration:reflection_budget")
    }

    public func setSubconsciousMasterEnabled(_ enabled: Bool) async -> NativeSubconsciousRuntimeState {
        preferenceDefaults.set(enabled, forKey: Self.enabledKey)

        let alreadyBootstrapped = bootstrapTask != nil
        await refreshConfiguration()
        if enabled {
            if alreadyBootstrapped {
                await bootstrap()
                await enterDoor()
                defer { leaveDoor() }
                do {
                    if let cognitiveStoreOpeningFailure {
                        throw PersistenceCoreError.ioFailure(cognitiveStoreOpeningFailure)
                    }
                    try await substrate.restorePersistentState()
                    bootstrapFailure = nil
                } catch {
                    bootstrapFailure = "cognitive restore failed: \(error.localizedDescription)"
                    await substrate.recordReceipt(
                        kind: "lifecycle.restore_failed",
                        payload: .object(["error": .string(String(describing: error))])
                    )
                }
                await refreshOrganismBodySchema(reason: "subconscious enabled")
                await persistOrganismContinuity(reason: "subconscious enabled")
                await startPursuitRefresh()
            } else {
                await bootstrap()
            }
        }
        await resumeAttentionIfEnabled()
        await rescheduleResidualRepairDeadline()
        await rescheduleCognitionMaintenanceDeadline()
        publishRuntimeChange(reason: "configuration:subconscious_master")
        return await subconsciousRuntimeState()
    }

    public func refreshAfterOnboardingTransition() async -> NativeSubconsciousRuntimeState {
        await bootstrap()
        await refreshConfiguration()
        let organism = await organismKernel.snapshot()
        if organism.enabled {
            await refreshOrganismBodySchema(reason: "onboarding transition")
            await persistOrganismContinuity(reason: "onboarding transition")
        } else {
            bodyReadOrder.write { cachedBodyRead = nil }
        }
        await rescheduleResidualRepairDeadline()
        await rescheduleCognitionMaintenanceDeadline()
        publishRuntimeChange(reason: "configuration:onboarding_transition")
        return await subconsciousRuntimeState()
    }

    nonisolated static func initializeMissingInnerLifePreferences(
        dataRoot: URL, defaults: UserDefaults
    ) {
        guard NativeAgentPublicSafety.hasCompletedOnboarding(dataRoot: dataRoot),
              defaults.object(forKey: enabledKey) == nil else { return }
        NativeContextFlowConfiguration.initializeMissingInnerLifeMode(defaults: defaults)
        for key in [capsuleKey, backgroundKey, reflectionKey, organismKernelEnabledKey] where defaults.object(forKey: key) == nil {
            defaults.set(true, forKey: key)
        }
        if defaults.object(forKey: reflectionBudgetKey) == nil {
            defaults.set(2, forKey: reflectionBudgetKey)
        }
        defaults.set(true, forKey: enabledKey)
    }

    nonisolated static func innerLifeIsOn(
        defaults: UserDefaults, environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        defaults.object(forKey: enabledKey) == nil || defaults.bool(forKey: enabledKey)
            || environment["NATIVE_AGENT_COGNITION_ENABLED"] == "1"
    }

    nonisolated static func suspendedActivities(defaults: UserDefaults) -> [String] {
        [(capsuleKey, "thought summary"), (backgroundKey, "background thinking"), (reflectionKey, "reflection"),
         (organismKernelEnabledKey, "moods and energy"), (StudioWanderLane.enabledDefaultsKey, "my hour")]
            .filter { defaults.object(forKey: $0.0) as? Bool ?? true }
            .map { $0.1 }
    }

    static func loadConfiguration(
        defaults: UserDefaults = .standard,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> CognitiveConfiguration {
        let env = environment
        let enabled = innerLifeIsOn(defaults: defaults, environment: env)
        let capsuleEnabled = enabled && (
            defaults.object(forKey: capsuleKey) as? Bool ?? true
        )
        let backgroundEnabled = enabled && (
            defaults.object(forKey: backgroundKey) as? Bool ?? true
        )
        let reflectionEnabled = enabled && (
            defaults.object(forKey: reflectionKey) as? Bool ?? true
                || env["NATIVE_AGENT_COGNITION_REFLECTION_ENABLED"] == "1"
        )
        let budgetDefault = reflectionEnabled ? 2 : 0
        let storedBudget = defaults.object(forKey: reflectionBudgetKey) as? Int
        let budget = max(0, storedBudget ?? budgetDefault)
        return CognitiveConfiguration(
            enabled: enabled,
            persistenceEnabled: enabled,
            capsuleInjectionEnabled: capsuleEnabled,
            backgroundMicrocyclesEnabled: backgroundEnabled,
            reflectiveCallsEnabled: reflectionEnabled,
            maximumActiveNodes: 256,
            defaultDecayHalfLife: CognitiveConfiguration.turnHalfLife,
            maximumCapsuleCharacters: 4_000,
            maximumWorkspaceItems: 12,
            dailyReflectionCallBudget: budget,
            reflectionSurface: "cognition_reflection"
        )
    }

    nonisolated static func organismConfigurationForLaunch(
        dataRoot: URL,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        defaults: UserDefaults = .standard
    ) -> OrganismConfiguration {
        if NativeAgentPublicSafety.shouldForceNeutralOrganism(dataRoot: dataRoot, environment: environment) {
            return .disabled
        }
        let enabled = innerLifeIsOn(defaults: defaults, environment: environment)
            && ((defaults.object(forKey: organismKernelEnabledKey) as? Bool ?? true)
                || environment["NATIVE_AGENT_ORGANISM_KERNEL_ENABLED"] == "1")
        return OrganismConfiguration(enabled: enabled)
    }

    private static let enabledKey = "cognitiveSubstrateEnabled"
    private static let capsuleKey = "cognitiveSubstrateCapsuleEnabled"
    private static let backgroundKey = "cognitiveSubstrateBackgroundEnabled"
    private static let reflectionKey = "cognitiveSubstrateReflectionEnabled"
    private static let reflectionBudgetKey = "cognitiveSubstrateDailyReflectionBudget"
    static let organismKernelEnabledKey = "organismKernelEnabled"
}
