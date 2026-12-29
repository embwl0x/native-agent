import Synchronization
import MindCore
import Foundation
import SenseCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import ProviderRouting
// Blueprint: | `NativeCognitionRuntime+SourceWakes.swift` | Source observations, an account or model arriving among them, the live care stories handed to recall and cleared when the mind is disabled or closes, and checked care-movement consumption |

struct CognitiveSourceWakes: Sendable {
    var canonObservation: Task<Void, Never>?
    var horizonObservation: Task<Void, Never>?
    var peopleObservation: Task<Void, Never>?
    var clockObservation: Task<Void, Never>?
    var thinkingObservation: Task<Void, Never>?
    var hourReading: ScopedWaiter?
    var careObservation: Task<Void, Never>?
    var careMoments: Set<String> = []
    var canonReady = false
    var canonInputs: [URL: SnapshotTailOpLog.FileStamp]?
    var horizonReady = false
    var canonDirty = true
    var canonNextAt: Date?
    var horizon = HorizonSources()
    var clockDirty = true
    var sourceTimesDirty = true

    func cancelObservations() {
        canonObservation?.cancel()
        horizonObservation?.cancel()
        peopleObservation?.cancel()
        clockObservation?.cancel()
        thinkingObservation?.cancel()
        careObservation?.cancel()
    }
}

extension NativeCognitionRuntime {
    nonisolated static func afterInclusiveBoundary(_ date: Date) -> Date {
        Date(timeIntervalSinceReferenceDate: date.timeIntervalSinceReferenceDate.nextUp)
    }
    private nonisolated static func canonInputPaths(at root: URL) throws -> [URL] {
        let studio = StudioStore(dataRoot: root)
        let archives = try studio.journalArchivePaths()
        return ["memory/memory.sqlite", "memory/memory.sqlite-wal", "workflows/approvals/requests.json"].map { root.appendingPathComponent($0) }
            + [studio.canonPath, studio.canonRecallHitsPath, studio.journalPath, studio.journalAmendmentsPath] + archives
    }

    private nonisolated static func canonInputStamps(at root: URL) -> [URL: SnapshotTailOpLog.FileStamp]? {
        var stamps: [URL: SnapshotTailOpLog.FileStamp] = [:]
        do {
            for path in try canonInputPaths(at: root) {
                guard let stamp = SnapshotTailOpLog.fileStamp(path) else {
                    throw PersistenceCoreError.ioFailure("Canon input metadata is unavailable: " + path.path)
                }
                stamps[path] = stamp
            }
        } catch { _ = bodySourceFailure(error, source: "canon source arming"); return nil }
        return stamps
    }

    private nonisolated static func canonSourceEvents(at root: URL) -> AsyncStream<Void> {
        let pair = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let directory = FileChangeWatcher(paths: [StudioStore(dataRoot: root).journalDirectory]) {
            [continuation = pair.continuation] _ in continuation.yield(())
        }
        let relay: Task<Void, Never>?
        do {
            let files = EventDeadlinePhysiology.storeAndFileEvents(paths: try canonInputPaths(at: root))
            relay = Task { [continuation = pair.continuation] in
                for await _ in files {
                    guard !Task.isCancelled else { return }
                    continuation.yield(())
                }
            }
        } catch {
            _ = bodySourceFailure(error, source: "canon source arming")
            relay = nil
        }
        pair.continuation.onTermination = { _ in
            directory.cancel()
            relay?.cancel()
        }
        return pair.stream
    }

    func startCognitiveSourceObservations() {
        guard !isAdmissionClosed, sourceWakes.clockObservation == nil else { return }
        OrganJudge.beat(Self.reflectionOrgan, .nothing, note: "armed; waiting for dream or replay evidence")
        startRhythmObservation()
        let root = dataRoot
        let memory = ["memory/memory.sqlite", "memory/memory.sqlite-wal"].map { root.appendingPathComponent($0) }
        let desk = [DeskStore(dataRoot: root).opsPath, DeskStore(dataRoot: root).basePath]
        let preferences = root.appendingPathComponent("user_prefs.json")
        let approvals = root.appendingPathComponent("workflows/approvals/requests.json")
        let canonEvents: @Sendable () -> AsyncStream<Void> = {
            Self.canonSourceEvents(at: root)
        }
        let groups: [HorizonSource: [URL]] = [
            .memory: memory, .desk: desk, .jobs: [AgentJobStore(dataRoot: root).fileURL],
            .peers: [root.appendingPathComponent("agents/peers.json")], .approvals: [approvals]
        ]
        let sources = Dictionary(uniqueKeysWithValues: groups.flatMap { source, paths in
            paths.map { ($0.standardizedFileURL, source) }
        })
        let ringing = Mutex(Set<HorizonSource>())
        let horizonEvents = EventDeadlinePhysiology.storeAndFileEvents(paths: Array(sources.keys)) { path in
            if let source = sources[path] { _ = ringing.withLock { $0.insert(source) } }
        }
        let clock = EventDeadlinePhysiology.storeAndFileEvents(paths: [preferences], notifications: [
            .NSCalendarDayChanged, .NSSystemTimeZoneDidChange, .NSSystemClockDidChange
        ])
        sourceWakes.canonObservation = Task { [weak self] in
            guard var events = await self?.admittedSourceEvents(canonEvents) else { return }
            await self?.canonSourceChanged()
            while !Task.isCancelled {
                for await _ in events {
                    guard let next = await self?.admittedSourceEvents(canonEvents) else { return }
                    events = next
                    await self?.canonSourceChanged()
                    break
                }
            }
        }
        sourceWakes.horizonObservation = Task { [weak self] in
            await self?.horizonSourceChanged(HorizonSource.all)
            for await _ in horizonEvents {
                guard !Task.isCancelled else { return }
                let changed = ringing.withLock { sources in
                    defer { sources.removeAll(keepingCapacity: true) }
                    return sources
                }
                if !changed.isEmpty { await self?.horizonSourceChanged(changed) }
            }
        }
        let people = EventDeadlinePhysiology.storeAndFileEvents(paths: [root.appendingPathComponent("agents/peers.json")])
        sourceWakes.peopleObservation = Task { [weak self] in
            await self?.substrate.refreshCarePeople()
            for await _ in people {
                guard !Task.isCancelled else { return }
                await self?.substrate.refreshCarePeople()
            }
        }
        sourceWakes.clockObservation = Task { [weak self] in
            await self?.clockSourceChanged()
            for await _ in clock {
                guard !Task.isCancelled else { return }
                await self?.clockSourceChanged()
            }
        }
        let choices = ProviderRouter.choicePaths(dataRoot: root) + ((try? ProviderRouter.observationPaths(dataRoot: root)) ?? [])
        let accounts = EventDeadlinePhysiology.storeAndFileEvents(paths: Array(Set(choices)),
            notifications: [ChatGPTAccountModelRefresh.DidRefresh.name, ProviderHolds.DidChange.name])
        sourceWakes.thinkingObservation = Task { [weak self] in
            for await _ in accounts {
                guard !Task.isCancelled else { return }
                await self?.thinkingBecamePossible()
            }
        }
        let careChanges = EventDeadlinePhysiology.storeAndFileEvents(paths:
            ["cognition/cognition.sqlite", "cognition/cognition.sqlite-wal"].map { root.appendingPathComponent($0) })
        sourceWakes.careObservation = Task { [weak self] in
            await self?.caresSourceChanged()
            for await _ in careChanges {
                guard !Task.isCancelled else { return }
                await self?.caresSourceChanged()
            }
        }
    }

    private func admittedSourceEvents(_ make: @Sendable () -> AsyncStream<Void>) -> AsyncStream<Void>? {
        guard !isAdmissionClosed, !Task.isCancelled else { return nil }
        return make()
    }

    private func canonSourceChanged() async {
        guard !isAdmissionClosed else { return }
        let inputs = Self.canonInputStamps(at: dataRoot)
        sourceWakes.canonReady = inputs != nil
        let changed = inputs == nil || inputs != sourceWakes.canonInputs
        sourceWakes.canonInputs = inputs
        if changed {
            sourceWakes.canonDirty = true
            await rescheduleResidualRepairDeadline()
        }
    }

    private func horizonSourceChanged(_ changed: Set<HorizonSource>) {
        guard !isAdmissionClosed else { return }
        sourceWakes.horizonReady = true
        sourceWakes.horizon.dirty.formUnion(changed)
        if mindStarted, horizonRefreshTask == nil { considerHorizonExpectations() }
    }

    func thermalPressureChanged() {
        guard !isAdmissionClosed else { return }
        publishRuntimeChange(reason: "body:thermal")
    }

    private func clockSourceChanged() async {
        guard !isAdmissionClosed else { return }
        rhythm.dirty = true
        sourceWakes.clockDirty = true
        sourceWakes.canonDirty = true
        sourceWakes.horizon.dirty = HorizonSource.all
        bodyReadOrder.write { cachedBodyRead = nil }
        await rescheduleCognitionMaintenanceDeadline(force: true)
        await rescheduleResidualRepairDeadline()
        guard !isAdmissionClosed, !Task.isCancelled else { return }
        await EngineDaySense.post(dataRoot: dataRoot)
    }

    func handLivedStories() async {
        guard !isAdmissionClosed else { return }
        var lived: [CognitiveCare]?
        if await substrate.configurationSnapshot().enabled {
            guard let restored = await substrate.livedCares() else { return }
            lived = restored
        }
        guard let touched = contextFlow.livedStories.replace(lived) else { return }
        await DerivedStateInvalidationCenter.shared.publish(DerivedSourceChange(
            namespace: LivedMomentContext.namespace, stableID: "cares", operation: .changed,
            reason: lived == nil ? "care_stories_cleared" : "care_story_changed", touchedMemoryIDs: Set(touched.map(\.uuidString))))
    }

    func caresSourceChanged() async {
        guard !isAdmissionClosed, !Task.isCancelled else { return }
        await handLivedStories()
        guard let cares = await substrate.careStories() else { return }
        var seen: Set<String> = []
        var moved: [(care: CognitiveCare, index: Int, once: String)] = []
        for care in cares {
            for (index, moment) in care.story.enumerated() {
                let milliseconds = (moment.at.timeIntervalSince1970 * 1_000).rounded()
                guard milliseconds.isFinite, milliseconds >= Double(Int64.min), milliseconds < Double(Int64.max) else { continue }
                let base = "care:\(care.id.uuidString):\(Int64(milliseconds))"
                var once = base, occurrence = 1
                while seen.contains(once) { occurrence += 1; once = base + "#\(occurrence)" }
                seen.insert(once)
                guard !sourceWakes.careMoments.contains(once), care.fadedAt == nil, !Task.isCancelled else { continue }
                moved.append((care, index, once))
            }
        }
        sourceWakes.careMoments.formIntersection(seen)
        for (care, index, once) in moved {
            do {
                guard try await careMoved(care, at: index, once: once) else { continue }
                sourceWakes.careMoments.insert(once)
            } catch is CancellationError {
                return
            } catch {
                nativeLog("cognition: the movement %@ is unread: %@", once, error.localizedDescription)
            }
        }
    }

    private func careMoved(_ care: CognitiveCare, at index: Int, once: String) async throws -> Bool {
        guard let moment = care.story.dropFirst(index).first else {
            throw PersistenceCoreError.ioFailure("The care movement is missing: " + once)
        }
        let bar = CognitiveSubstrate.careReleasePressure
        if let pressure = moment.pressure, pressure.before < bar, pressure.after >= bar,
           ![Attention.stream + "/", DeskItem.workPrefix].contains(where: { moment.source.hasPrefix("exchange:" + $0) }) {
            if moment.source.hasPrefix(Happening.id(once: "")) {
                guard let heard = try await Attention.weighedWorth(moment.source, dataRoot: dataRoot) else { return false }
                if heard.worth > 0, try await substrate.attentionNodeKeys(survivingAs: care.id).contains(heard.node) { return true }
            }
            let happening = Happening(.`self`, subject: "care:" + care.id.uuidString, door: "care", who: "self",
                words: care.about + ": " + moment.felt + " — " + moment.note, once: once,
                care: care.id.uuidString, moved: moment.moved, open: pressure.open)
            await Attention.post(happening, dataRoot: dataRoot).value
            guard try await ExperienceStore.at(dataRoot).experience(happening.id) != nil else {
                throw PersistenceCoreError.ioFailure("The care movement happening has not been committed: " + happening.id)
            }
        }
        return true
    }

    func nextCognitiveSourceWake(at: Date) -> Date? {
        let canon = backgroundThinkingEnabled && sourceWakes.canonReady && studioCanonTask == nil ? (sourceWakes.canonDirty
            ? lastStudioCanonTendingAt?.addingTimeInterval(Self.studioCanonTendingMinimumInterval) ?? at
            : sourceWakes.canonNextAt) : nil
        let horizon = sourceWakes.horizonReady && horizonRefreshTask == nil ? (sourceWakes.horizon.needsRefresh
            ? at
            : sourceWakes.horizon.deadlines.values.min()) : nil
        let rhythmAt = rhythm.refresh == nil ? (rhythm.dirty ? at : [rhythm.due, rhythm.nightDue].compactMap { $0 }.min()) : nil
        return [canon, horizon, rhythmAt].compactMap { $0 }.min()
    }

}
