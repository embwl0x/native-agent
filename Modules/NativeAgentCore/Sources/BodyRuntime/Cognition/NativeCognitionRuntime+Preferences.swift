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
        !isAdmissionClosed && clockOffReason(explicit: false) == nil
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
        var configuration = Self.loadConfiguration(defaults: preferenceDefaults)
        do {
            let routing = ProviderRouter(dataRoot: dataRoot)
            _ = try await routing.checkedRoutingSnapshot()
            providerRoutingFailure = nil
        } catch {
            configuration.reflectiveCallsEnabled = false
            providerRoutingFailure = "cognitive provider state unavailable: \(error.localizedDescription)"
        }
        await substrate.configure(configuration)
        await handLivedStories()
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
        await hearOwed()
    }

    private func masterChanged(_ enabled: Bool) async {
        NotificationCenter.default.post(OwnWork.Changed())
        guard attention.opened, !isAdmissionClosed else { return }
        if enabled { considerRhythm(runNow: true) }
        do {
            let owed = try await Attention.owed(dataRoot: dataRoot).filter {
                $0.happening?.route == nil || $0.happening?.route == Attention.stream
            }
            if enabled { await open(owed) } else { _ = await currentNightInvitations(owed) }
        } catch { attentionFailed("opening", subject: "owed", error: error) }
    }

    func setReplyInfluence(_ part: ReplyInfluence, enabled: Bool) async {
        preferenceDefaults.set(enabled, forKey: part.key)
        await refreshConfiguration()
        publishRuntimeChange(reason: "configuration:reply")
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
            await bootstrap()
            if alreadyBootstrapped {
                await enterDoor()
                defer { leaveDoor() }
                await restoreSubstrate()
                await refreshOrganismBodySchema()
                await persistOrganismContinuity(reason: "subconscious enabled")
                await startPursuitRefresh()
            }
        }
        await resumeAttentionIfEnabled()
        await rescheduleResidualRepairDeadline()
        await rescheduleCognitionMaintenanceDeadline()
        await masterChanged(enabled)
        publishRuntimeChange(reason: "configuration:subconscious_master")
        return await subconsciousRuntimeState()
    }

    public func refreshAfterOnboardingTransition() async -> NativeSubconsciousRuntimeState {
        await bootstrap()
        await refreshConfiguration()
        let organism = await organismKernel.snapshot()
        if organism.enabled {
            await refreshOrganismBodySchema()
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
        for key in [backgroundKey, reflectionKey, organismKernelEnabledKey] where defaults.object(forKey: key) == nil {
            defaults.set(true, forKey: key)
        }
        if defaults.object(forKey: reflectionBudgetKey) == nil {
            defaults.set(2, forKey: reflectionBudgetKey)
        }
        defaults.set(true, forKey: enabledKey)
    }

    nonisolated static func innerLifeIsOn(defaults: UserDefaults) -> Bool {
        defaults.object(forKey: enabledKey) == nil || defaults.bool(forKey: enabledKey)
    }

    func suspendedActivities(defaults: UserDefaults) -> [String] {
        var parts = [(Self.backgroundKey, "background thinking"), (Self.reflectionKey, "reflection"),
                     (Self.organismKernelEnabledKey, "energy and body clock"), ("selfImprovementEnabled", "overnight revision")]
            .filter { defaults.object(forKey: $0.0) as? Bool ?? true }.map { $0.1 }
        if OwnWork.saved(defaults) != .off { parts.append("my own work") }
        for part in [ReplyInfluence.feelings, .associations] where part.enabled(defaults) { parts.append(part.title.lowercased()) }
        do {
            let policy = try DreamREMGatePolicy(policy: TrustCenter(dataRoot: dataRoot).loadSavedPolicyChecked())
            if policy.dreamSaved { parts.append("dreams") }
            if policy.remCycleEnabled { parts.append("weekly consolidation") }
        } catch { parts.append("night settings unreadable") }
        return parts
    }

    static func replySettings(_ defaults: UserDefaults = .standard) -> (enabled: Bool, associations: Bool) {
        let enabled = innerLifeIsOn(defaults: defaults)
        return (enabled, enabled && ReplyInfluence.associations.enabled(defaults))
    }

    static func backgroundIsOn(_ defaults: UserDefaults) -> Bool {
        defaults.object(forKey: backgroundKey) as? Bool ?? true
    }

    static func loadConfiguration(defaults: UserDefaults) -> CognitiveConfiguration {
        let (enabled, associations) = replySettings(defaults)
        let feelings = ReplyInfluence.feelings.enabled(defaults)
        let reflectionEnabled = enabled && (
            defaults.object(forKey: reflectionKey) as? Bool ?? true
        )
        let budgetDefault = reflectionEnabled ? 2 : 0
        let storedBudget = defaults.object(forKey: reflectionBudgetKey) as? Int
        let budget = max(0, storedBudget ?? budgetDefault)
        var configuration = CognitiveConfiguration(
            enabled: enabled,
            persistenceEnabled: enabled,
            capsuleInjectionEnabled: enabled && (feelings || associations),
            backgroundMicrocyclesEnabled: enabled && backgroundIsOn(defaults),
            reflectiveCallsEnabled: reflectionEnabled,
            maximumActiveNodes: 256,
            defaultDecayHalfLife: CognitiveConfiguration.turnHalfLife,
            maximumCapsuleCharacters: 4_000,
            maximumWorkspaceItems: 12,
            dailyReflectionCallBudget: budget,
            reflectionSurface: "cognition_reflection"
        )
        configuration.replyVoice = ReplyInfluence.voice.enabled(defaults)
        configuration.replyFeelings = feelings
        configuration.replyAssociations = associations
        return configuration
    }

    nonisolated static func organismConfigurationForLaunch(
        dataRoot: URL,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        defaults: UserDefaults = .standard
    ) -> OrganismConfiguration {
        if NativeAgentPublicSafety.shouldForceNeutralOrganism(dataRoot: dataRoot, environment: environment) {
            return .disabled
        }
        let enabled = innerLifeIsOn(defaults: defaults)
            && (defaults.object(forKey: organismKernelEnabledKey) as? Bool ?? true)
        return OrganismConfiguration(enabled: enabled)
    }

    private static let enabledKey = "cognitiveSubstrateEnabled"
    private static let backgroundKey = "cognitiveSubstrateBackgroundEnabled"
    private static let reflectionKey = "cognitiveSubstrateReflectionEnabled"
    private static let reflectionBudgetKey = "cognitiveSubstrateDailyReflectionBudget"
    static let organismKernelEnabledKey = "organismKernelEnabled"
}
