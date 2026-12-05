import DeskCore
import MacNerves
import Foundation
import Synchronization
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import Observation
import MindCore
// Blueprint: | `CognitionViewFacade.swift` | Read and control cognition, diary and context health |

@MainActor
@Observable
public final class CognitionViewFacade {
    public nonisolated let dataRoot: URL
    public nonisolated let mind: MindLifetime?
    public nonisolated var runtime: NativeCognitionRuntime? { mind?.runtime }

    public var detail: CognitiveObservatoryDetail?
    public var contextFlowHealth: ContextFlowObservatoryHealthState = .unavailable
    public private(set) var contextFlowHealthCheckedAt: Date?
    public var subconsciousRuntime: NativeSubconsciousRuntimeState?
    public var reflectionRoute: NativeReflectionRouteStatus?
    public private(set) var diary: DreamDiary?
    public private(set) var diaryError: String?
    @ObservationIgnored private var diaryLimit = 60
    @ObservationIgnored private let diaryRead = LatestRead()
    @ObservationIgnored private var diaryWatch: FileChangeWatcher?

    public nonisolated let livingStatus = LivingStatusOwner()
    @ObservationIgnored private nonisolated let latestDreamGateCache = Mutex<(stamp: SnapshotTailOpLog.FileStamp, enabled: Bool)?>(nil)
    @ObservationIgnored private let observatoryLatest = LatestRead()
    @ObservationIgnored private let detailRead = LatestRead()
    @ObservationIgnored private let vitalsRead = LatestRead()

    public nonisolated init(dataRoot: URL, mind: MindLifetime? = nil) {
        self.dataRoot = dataRoot
        self.mind = mind
    }

    public nonisolated func changes() async -> AsyncStream<NativeCognitionRuntimeChange> {
        guard let mind else { return AsyncStream { $0.finish() } }
        return mind.changes()
    }

    /// With no mind running the detail is gone, never the last mind's detail shown as current.
    public func refreshDetail() async {
        _ = await detailRead.read({ await runtime?.observatoryDetail() }, publish: { read in
            detail = read
        })
    }

    public func refreshVitals() async {
        _ = await vitalsRead.read({
            let subconscious = await runtime?.subconsciousRuntimeState()
            let route = await runtime?.reflectionRouteStatus()
            return (subconscious, route)
        }, publish: { subconsciousRuntime = $0.0; reflectionRoute = $0.1 })
    }

    public nonisolated func setDreamCycleEnabled(_ enabled: Bool) async throws -> TrustPolicy {
        try await TrustPolicyToolWriter.applyTrustPolicyPatch(
            body: [
                "personalityPolicy": ["dream_cycle_enabled": enabled],
                "trainingPolicy": ["dream_scheduler": enabled],
            ],
            dataRoot: dataRoot
        )
    }

    public nonisolated func setRemCycleEnabled(_ enabled: Bool) async throws -> TrustPolicy {
        try await TrustPolicyToolWriter.applyTrustPolicyPatch(
            body: ["trainingPolicy": ["rem_cycle_enabled": enabled]], dataRoot: dataRoot
        )
    }

    /// Publish to the page root; enable Context Flow defaults only when unset.
    public func setInnerLifeEnabled(
        _ enabled: Bool,
        runtime: NativeCognitionRuntime,
        contextFlow: NativeContextFlowRuntime
    ) async -> (state: NativeSubconsciousRuntimeState, contextFlowReady: Bool) {
        let budget = UserDefaults.standard.object(forKey: "cognitiveSubstrateDailyReflectionBudget") as? Int ?? 2
        let state = await runtime.setSubconsciousMasterEnabled(
            enabled,
            reflectionBudget: enabled ? max(1, budget) : 0
        )
        subconsciousRuntime = state
        await refreshVitals()

        var contextFlowReady = true
        if enabled {
            let status: NativeContextFlowModeStatus
            if UserDefaults.standard.object(forKey: NativeContextFlowConfiguration.modeDefaultsKey) == nil {
                status = await contextFlow.setMode(.active)
            } else {
                status = await contextFlow.modeStatus()
            }
            if let mode = status.effectiveMode, status.unavailableReason == nil {
                contextFlowReady = mode.rawValue == UserDefaults.standard.string(
                    forKey: NativeContextFlowConfiguration.modeDefaultsKey)
            } else {
                contextFlowReady = false
            }
        }
        return (state, contextFlowReady)
    }

    public nonisolated func organismSnapshot() async -> OrganismSnapshot? {
        await runtime?.organismSnapshot()
    }

    public nonisolated func towardRead() async -> OrganismTowardRead? {
        await runtime?.towardRead()
    }

    public nonisolated func moodWarmth() async -> Double {
        await runtime?.moodWarmth() ?? 0
    }

    public nonisolated func dreamGate() async throws -> DreamREMGatePolicy {
        try DreamREMGatePolicy(policy: SwiftNativeTrustCenter(dataRoot: dataRoot).loadSavedPolicyChecked())
    }

    /// Manual REM changes durable state: its effect-time gate must expose damaged authority, never an apparently enabled cycle.
    public nonisolated func dreamGateChecked() async throws -> DreamREMGatePolicy {
        let policy = try await SwiftNativeTrustCenter(dataRoot: dataRoot).loadTrustPolicyChecked()
        return try DreamREMGatePolicy(policy: policy)
    }

    public nonisolated func dreamEnabled() async throws -> Bool {
        try await dreamGate().dreamEnabled
    }

    public func dreamDiary(limit: Int = 30) async throws -> DreamDiary {
        diaryLimit = max(diaryLimit, limit)
        if diaryWatch == nil {
            let watcher = await FileChangeWatcher.armed(paths: [
                dataRoot.appendingPathComponent("dream_diary", isDirectory: true),
                SwiftNativeTrustCenter.policyURL(dataRoot: dataRoot)
            ]) { [weak self] _ in
                Task { @MainActor [weak self] in await self?.refreshDiary() }
            }
            if diaryWatch == nil { diaryWatch = watcher } else { watcher.cancel() }
        }
        let read: Result<DreamDiary, Error> = await diaryRead.read({
            do {
                let checked = try await dreamGateChecked()
                return .success(try await readDreamDiary(limit: diaryLimit, enabled: checked.dreamEnabled))
            } catch { return .failure(error) }
        }, publish: { result in
            switch result {
            case .success(let next):
                diary = next
                diaryError = nil
            case .failure(let error):
                diaryError = UserFacingError.message(error, action: "load the dream diary")
            }
        })
        let next = try read.get()
        return DreamDiary(entries: Array(next.entries.prefix(max(1, limit))), enabled: next.enabled,
                          totalEntries: next.totalEntries, unreadableEntries: next.unreadableEntries)
    }

    public nonisolated func latestDreamDiary() async -> Result<DreamDiary, Error> {
        do {
            let policyURL = SwiftNativeTrustCenter.policyURL(dataRoot: dataRoot)
            let before = SnapshotTailOpLog.fileStamp(policyURL)
            let enabled: Bool
            if let before, case .present = before,
               let cached = latestDreamGateCache.withLock({ $0 }), cached.stamp == before {
                enabled = cached.enabled
            } else {
                let checked = try await dreamGateChecked()
                enabled = checked.dreamEnabled
                if let before, case .present = before,
                   let after = SnapshotTailOpLog.fileStamp(policyURL), before == after {
                    latestDreamGateCache.withLock { $0 = (after, enabled) }
                } else {
                    latestDreamGateCache.withLock { $0 = nil }
                }
            }
            return .success(try await readDreamDiary(limit: 1, enabled: enabled))
        } catch {
            latestDreamGateCache.withLock { $0 = nil }
            return .failure(error)
        }
    }

    public func refreshDiary(limit: Int = 60) async {
        do { _ = try await dreamDiary(limit: limit) } catch { /* dreamDiary already published the failure. */ }
    }

    @concurrent nonisolated func readDreamDiary(limit: Int, enabled: Bool) async throws -> DreamDiary {
        let diary = dataRoot.appendingPathComponent("dream_diary", isDirectory: true)
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: diary.path, isDirectory: &isDirectory), !isDirectory.boolValue {
            throw DreamREMCycleError.underlying("dream_diary is not a directory")
        }
        let reader = FileBackedDreamDiary(dataRoot: dataRoot)
        let listing = reader.listEntriesChecked(limit: limit)
        guard !listing.storageUnreadable else {
            throw DreamREMCycleError.underlying("The dream diary or an archive directory could not be read.")
        }
        return DreamDiary(
            entries: listing.entries,
            enabled: enabled,
            totalEntries: listing.totalEntries,
            unreadableEntries: listing.unreadableEntries
        )
    }

    public nonisolated func dreamEntry(date: String) async throws -> DreamEntry {
        guard let entry = try FileBackedDreamDiary(dataRoot: dataRoot).getEntry(date) else {
            throw DreamREMCycleError.underlying("No dream entry for \(date) in \(dataRoot.appendingPathComponent("dream_diary").path)")
        }
        return entry
    }
}

extension CognitionViewFacade {
    public func refreshObservatory(
        contextFlowHealthRead: () async -> ContextFlowObservatoryHealthState
    ) async {
        await refreshDetail()
        await refreshContextFlowHealth(contextFlowHealthRead)
    }

    public func refreshContextFlowHealth(_ read: () async -> ContextFlowObservatoryHealthState) async {
        _ = await observatoryLatest.read({
            await read()
        }, publish: { nextContextFlowHealth in
            if contextFlowHealth != nextContextFlowHealth { contextFlowHealth = nextContextFlowHealth }
            contextFlowHealthCheckedAt = Date()
        })
    }
}
