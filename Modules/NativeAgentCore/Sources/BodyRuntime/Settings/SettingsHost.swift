import MindCore
import Foundation
import PersistenceCore
import NativeAgentShared
import ProviderRouting
// Blueprint: | `SettingsHost.swift` | Mounted Settings interface for checked reads and writes |

@MainActor
public protocol SettingsHost: AnyObject {
    var dataRootOverride: URL? { get }
    var trustPolicy: TrustPolicy? { get }
    var personality: PersonalityProfile? { get }
    var personalityError: String? { get }
    var dreamError: String? { get }
    var chatModel: String { get set }
    var chatReasoningEffort: String { get set }
    var chatFastMode: Bool { get set }
    var chatFileAccess: String { get set }
    var chatProvider: String { get }
    var searchServiceURL: String { get async throws }
    var platformSettings: [QuietSetting] { get }
    func phoneSetting(id: String) async throws -> QuietSetting?

    func saveChatBrainDefaultsFailure() async -> String?
    func saveMacControlPolicy(
        _ policy: MacControlPolicyWireSnapshot,
        comparedTo baseline: MacControlPolicyWireSnapshot,
        guardedByLockedPolicy: (@Sendable ([String: JSONValue]) throws -> Void)?
    ) async throws -> TrustPolicy
    func applySavedTrustPolicy(_ policy: TrustPolicy, status: String)
    func saveProviderGroupSelection(
        group: ProviderSurfaceGroup, providerID: String?, model: String?,
        reasoningEffort: String?, serviceTier: String?, clearOverride: Bool
    ) async throws -> ProviderGroupWriteResult
    func listQuietProviderAccounts() async throws -> [QuietProviderAccount]
    func agentAccessMode(from policy: TrustPolicy) -> String
    func applyTrustPreset(
        _ preset: MobileTrustAction.Preset,
        guardedByLockedPolicy: (@Sendable ([String: JSONValue]) throws -> Void)?
    ) async -> QuietTrustPresetOutcome
    func saveMultimodalPolicy(
        field: String, enabled: Bool,
        guardedByLockedPolicy: @escaping @Sendable ([String: JSONValue]) throws -> Void
    ) async throws -> TrustPolicy
    func dreamEnabled() async throws -> Bool
    func setDreamCycleEnabled(_ enabled: Bool) async -> Bool
    func setRemCycleEnabled(_ enabled: Bool) async -> Bool

    func setInnerLifeEnabled(_ enabled: Bool) async -> (enabled: Bool, problem: String?)
    func setCognitionLane(_ lane: QuietCognitionLane, enabled: Bool) async
    func setReflectionBudget(_ budget: Int) async
    func setContextFlowMode(_ mode: ContextFlowMode) async throws -> ContextFlowMode
    func setGlobalHotkeyEnabled(_ enabled: Bool)
    func savePersonalityName(_ name: String) async -> String?
    func savePersonalityUserName(_ name: String) async throws
    func saveSearchServiceURL(_ url: String) async throws
    func findSearchService(context: QuietSettingWrite) async throws -> String
    func lowerOnlyRows(forPage page: String?) throws -> [QuietSetting]
}
