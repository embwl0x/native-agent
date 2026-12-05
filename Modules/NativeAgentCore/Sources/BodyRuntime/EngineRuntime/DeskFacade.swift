import NativeAgentCore
import SenseCore
import MindCore
import MacNerves
import DeskCore
import Foundation
import Observation
import PersistenceCore
import NativeAgentShared
// Blueprint: | `DeskFacade.swift` | Publish checked Desk board revisions, live updates and waiting counts |

@MainActor
@Observable
public final class DeskFacade {
    public nonisolated let dataRoot: URL
    public nonisolated let vetoHandler: PursuitVeto
    private nonisolated let inbox: InboxFacade
    private nonisolated let approvals: ApprovalsFacade
    private nonisolated let bots: BotRunnerScheduler

    public private(set) var times: [OneClock.Time] = []
    public private(set) var timesFeedState: ClockFeedState?
    @ObservationIgnored private lazy var timesRead = LatestRead()

    public nonisolated init(dataRoot: URL, inbox: InboxFacade, approvals: ApprovalsFacade, bots: BotRunnerScheduler) {
        self.dataRoot = dataRoot
        self.vetoHandler = PursuitVeto(dataRoot: dataRoot)
        self.inbox = inbox
        self.approvals = approvals
        self.bots = bots
    }

    public nonisolated var store: SwiftNativeDeskStore {
        SwiftNativeDeskStore(dataRoot: dataRoot)
    }


    public var board: DeskBoardRead { page.board ?? DeskBoardRead() }
    public private(set) var page = DeskPageSnapshot.empty
    public var faceItem: String? {
        didSet { if faceItem != oldValue { faceDidChange?() } }
    }
    @ObservationIgnored var faceDidChange: (@MainActor () -> Void)?
    private var availableOverview: WorkOverview? {
        guard let overview = page.overview, overview.unavailable.isEmpty else { return nil }
        return overview
    }
    public var ownerWaitingCount: Int? { availableOverview?.needsYouCount }
    public var ownerWaitingKinds: [WorkOverviewReference.Kind: Int]? { availableOverview?.needsYouCounts }
    public private(set) var readCount = 0
    public private(set) var liveUpdateError: String?
    private struct RefreshSlot: Sendable {
        let id: UUID
        let task: Task<DeskPageSnapshot, Never>
        var waiters: Set<UUID> = []
    }

    @ObservationIgnored private lazy var boardRead = LatestRead()
    @ObservationIgnored private var activeRefresh: RefreshSlot?
    @ObservationIgnored private var queuedRefresh: RefreshSlot?
    @ObservationIgnored private var deadlineTask: Task<Void, Never>?
    @ObservationIgnored private var watcher: FileChangeWatcher?
    @ObservationIgnored private var busTask: Task<Void, Never>?
    @ObservationIgnored private var experienceTask: Task<Void, Never>?
    @ObservationIgnored private var inboxTask: Task<Void, Never>?
    @ObservationIgnored private var clockTask: Task<Void, Never>?
    @ObservationIgnored private var watchedPaths: Set<URL> = []

    public func loadBoard() async -> DeskBoardRead {
        await loadPage().board!
    }

    public func loadPage() async -> DeskPageSnapshot {
        if page.loaded, page.board != nil { return page }
        if let slot = [queuedRefresh, activeRefresh].compactMap({ $0 }).first(where: { !$0.task.isCancelled }) {
            let snapshot = await awaitRefresh(slot.id, task: slot.task)
            if snapshot.loaded, snapshot.board != nil { return snapshot }
        }
        return await refreshPage()
    }

    private nonisolated func readBoard() async -> (
        read: DeskBoardRead,
        boardItems: [DeskItem]?,
        stamp: SnapshotTailOpLog.FeedStamp?,
        lifeID: String?
    ) {
        var read = DeskBoardRead()
        read.revision = SwiftNativeDeskStore.currentRevision
        var boardItems: [DeskItem]?
        var stamp: SnapshotTailOpLog.FeedStamp?
        var lifeID: String?
        async let deskCirculation = store.readCirculation(at: Date(), locked: true)
        do {
            let circulation = try await deskCirculation
            read.deskState = circulation.state
            boardItems = circulation.boardItems
            stamp = circulation.stamp
            lifeID = circulation.lifeID
        } catch {
            read.deskError = Self.loadFailure(error)
        }
        do { read.agentJobs = .rows(try AgentJobStore(dataRoot: dataRoot).jobs()) }
        catch { read.agentJobs = .failed(error) }
        let overview = await loadOverview(read)
        read.overview = overview.overview
        read.approvals = overview.approvals
        read.inbox = overview.inbox
        return (read, boardItems, stamp, lifeID)
    }

    private nonisolated func loadOverview(_ board: DeskBoardRead) async -> (
        overview: WorkOverview,
        approvals: Result<[ApprovalRecord], Error>,
        inbox: Result<[NativeAgentShared.InboxItemRecord], Error>
    ) {
        async let approvalsRead = self.approvals.list()
        async let inboxRead = self.inbox.list()
        var unavailable: [String] = []
        if let reason = board.deskError { unavailable.append("Desk: \(reason)") }
        if let reason = board.agentJobs.unavailableReason { unavailable.append("Jobs: \(reason)") }
        var approvalRows: [ApprovalRecord] = []
        var inboxRows: [NativeAgentShared.InboxItemRecord] = []
        let approvals: Result<[ApprovalRecord], Error>
        let inbox: Result<[NativeAgentShared.InboxItemRecord], Error>
        var experiences: [Experience] = []
        do { experiences = try await ExperienceStore.at(dataRoot).projection() }
        catch { unavailable.append("Experiences: \(Self.loadFailure(error))") }
        do {
            approvalRows = try await approvalsRead
            approvals = .success(approvalRows)
        } catch {
            approvals = .failure(error)
            unavailable.append("Approvals: \(Self.loadFailure(error))")
        }
        do {
            inboxRows = try await inboxRead
            inbox = .success(inboxRows)
        } catch {
            inbox = .failure(error)
            unavailable.append("Inbox: \(Self.loadFailure(error))")
        }
        return (WorkOverviewRead.project(board: board, approvals: approvalRows,
            inbox: inboxRows, experiences: experiences, unavailable: unavailable, now: Date()), approvals, inbox)
    }

    deinit {
        watcher?.cancel()
        busTask?.cancel()
        experienceTask?.cancel()
        inboxTask?.cancel()
        clockTask?.cancel()
        activeRefresh?.task.cancel()
        queuedRefresh?.task.cancel()
        deadlineTask?.cancel()
    }


    /// What is on the one clock for the Desk's timer, read from the clock itself; an unreadable clock is unavailable, never an empty timer.
    @discardableResult
    public func timesFeed() async -> ClockFeedState {
        await timesRead.read({ await self.readTimes() }) { feed in
            timesFeedState = feed
            if case .current(let rows) = feed { times = rows }
        }
    }

    private nonisolated func readTimes() async -> ClockFeedState {
        do {
            var rows: [OneClock.Time] = []
            for owner in NativeAgentEngine.mindClockOwners { rows += try await OneClock.at(dataRoot).times(owner: owner) }
            return .current(rows.filter { !$0.isSourceDriven }.sorted { $0.next < $1.next })
        } catch {
            return .unavailable(error.localizedDescription)
        }
    }
}

extension DeskFacade {
    nonisolated var pageUpdatePaths: [URL] {
        [
            SwiftNativeDeskStore(dataRoot: dataRoot).opsPath,
            SwiftNativeDeskStore(dataRoot: dataRoot).basePath,
            SwiftNativeApprovalInbox(root: dataRoot).approvalsPath,
            dataRoot.appendingPathComponent("clock/times.json"),
            PersonRhythm.path(dataRoot),
            UserTurnStamp.url(dataRoot),
            AgentJobStore(dataRoot: dataRoot).fileURL,
            dataRoot.appendingPathComponent("bots/definitions", isDirectory: true),
            dataRoot.appendingPathComponent("bots/missed-runs.json"),
            DeskNagConfigStore(dataRoot: dataRoot).configPath,
            dataRoot.appendingPathComponent("trust/policy.json"),
        ]
    }

    public nonisolated func liveUpdatePaths() async throws -> [URL] {
        let paths = pageUpdatePaths
        for parent in Set(paths.map { $0.deletingLastPathComponent() }) {
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        }
        return paths
    }

    @discardableResult
    public func refresh() async -> Bool {
        let read = await refreshPage()
        return !Task.isCancelled && page.id == read.id
    }

    public func refreshPage() async -> DeskPageSnapshot {
        readCount += 1
        defer { readCount -= 1 }
        if let queued = queuedRefresh {
            return await awaitRefresh(queued.id, task: queued.task)
        }
        let id = UUID()
        let slot: RefreshSlot
        if let active = activeRefresh {
            let preceding = active.task
            let task = Task { @MainActor [weak self] () -> DeskPageSnapshot in
                _ = await preceding.value
                guard let self else { return DeskPageSnapshot.empty }
                if Task.isCancelled, self.page.loaded, self.page.board != nil {
                    self.finishRefresh(id)
                    return self.page
                }
                self.promoteRefresh(id)
                let snapshot = await self.readRevision()
                self.finishRefresh(id)
                return snapshot
            }
            slot = RefreshSlot(id: id, task: task)
            queuedRefresh = slot
        } else {
            let task = Task { @MainActor [weak self] () -> DeskPageSnapshot in
                guard let self else { return DeskPageSnapshot.empty }
                if Task.isCancelled, self.page.loaded, self.page.board != nil {
                    self.finishRefresh(id)
                    return self.page
                }
                let snapshot = await self.readRevision()
                self.finishRefresh(id)
                return snapshot
            }
            slot = RefreshSlot(id: id, task: task)
            activeRefresh = slot
        }
        return await awaitRefresh(slot.id, task: slot.task)
    }

    private func awaitRefresh(_ slotID: UUID, task: Task<DeskPageSnapshot, Never>) async -> DeskPageSnapshot {
        let waiter = UUID()
        addWaiter(waiter, to: slotID)
        return await withTaskCancellationHandler {
            let snapshot = await task.value
            removeWaiter(waiter, from: slotID)
            return snapshot
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.releaseWaiter(waiter, from: slotID)
            }
        }
    }

    private func addWaiter(_ waiter: UUID, to slotID: UUID) {
        if activeRefresh?.id == slotID { activeRefresh?.waiters.insert(waiter) }
        else if queuedRefresh?.id == slotID { queuedRefresh?.waiters.insert(waiter) }
    }

    private func removeWaiter(_ waiter: UUID, from slotID: UUID) {
        if activeRefresh?.id == slotID { activeRefresh?.waiters.remove(waiter) }
        else if queuedRefresh?.id == slotID { queuedRefresh?.waiters.remove(waiter) }
    }

    private func releaseWaiter(_ waiter: UUID, from slotID: UUID) {
        if activeRefresh?.id == slotID {
            activeRefresh?.waiters.remove(waiter)
            if activeRefresh?.waiters.isEmpty == true {
                activeRefresh?.task.cancel()
                activeRefresh = nil
            }
        } else if queuedRefresh?.id == slotID {
            queuedRefresh?.waiters.remove(waiter)
            if queuedRefresh?.waiters.isEmpty == true {
                queuedRefresh?.task.cancel()
                queuedRefresh = nil
            }
        }
    }

    private func promoteRefresh(_ id: UUID) {
        guard let queued = queuedRefresh, queued.id == id else { return }
        queuedRefresh = nil
        activeRefresh = queued
    }

    private func finishRefresh(_ id: UUID) {
        if activeRefresh?.id == id { activeRefresh = nil }
        if queuedRefresh?.id == id { queuedRefresh = nil }
    }

    private func readRevision() async -> DeskPageSnapshot {
        await boardRead.read {
            await buildRevision()
        } publish: { snapshot in
            page = snapshot
            faceDidChange?()
            deadlineTask?.cancel()
            deadlineTask = snapshot.rows.deadline.map { deadline in
                Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) }
                    catch { return }
                    await self?.signalRefresh()
                }
            }
        }
    }

    /// The complete page revision is built away from the observable owner; only watch lifecycle, clock publication and the final snapshot
    /// publication hop back. Every store read and row calculation runs here.
    @concurrent nonisolated private func buildRevision() async -> DeskPageSnapshot {
        let bound = await bindLiveUpdates()
        let loaded = await readBoard()
        var snapshot = DeskPageSnapshot(read: loaded.read, boardItems: loaded.boardItems)
        if !bound { _ = await bindLiveUpdates() }
        _ = await timesFeed()
        snapshot.times = await times
        do {
            let timing = try await bots.effectiveSchedule()
            snapshot.missedBots = try DeskMissedBot.load(root: dataRoot, timing: timing)
            if timing.unattended { snapshot.timedBots = try DeskTimedBot.load(root: dataRoot, timing: timing) }
        } catch {
            snapshot.botScheduleError = "Helper schedules could not be read: \(error.localizedDescription). Repair the saved helper definitions and schedules."
        }
        snapshot.now = Date()
        do { snapshot.nagConfig = try await DeskNagConfigStore(dataRoot: dataRoot).loadChecked() }
        catch {
            snapshot.nagConfigError = "Reminder settings are unavailable: \(error.localizedDescription). "
                + "Repair the saved reminder settings before changing them."
        }
        do {
            let hour = try await Self.residentHour(dataRoot: dataRoot)
            snapshot.wanderHour = DeskWanderHourPresentation.state(entry: hour)
        } catch {
            snapshot.wanderHour = .line(text: "My hour’s thought record is unavailable.", symbol: "exclamationmark.triangle")
        }
        snapshot.plan = snapshot.board?.deskState != nil
            ? await store.readBoardPlan(
                at: snapshot.now,
                boardItems: snapshot.boardItems,
                expectedStamp: loaded.stamp,
                expectedLifeID: loaded.lifeID
            )
            : DeskSequencing.Plan()
        snapshot.rows = DeskPageContent.project(snapshot: snapshot, now: snapshot.now)
        return snapshot
    }

    public func signalRefresh() async { _ = await refresh() }

    private func bindLiveUpdates() async -> Bool {
        if inboxTask == nil {
            let changes = await ForPerson.at(dataRoot).changes()
            inboxTask = Task { [weak self] in
                for await _ in changes {
                    guard !Task.isCancelled else { return }
                    await self?.signalRefresh()
                }
            }
        }
        if clockTask == nil {
            let changes = EventDeadlinePhysiology.storeAndFileEvents(paths: [], notifications: [
                .NSSystemClockDidChange, .NSSystemTimeZoneDidChange, .NSCalendarDayChanged,
            ])
            clockTask = Task { [weak self] in
                for await _ in changes {
                    guard !Task.isCancelled else { return }
                    await self?.signalRefresh()
                }
            }
        }
        if experienceTask == nil {
            let changes = await ExperienceStore.at(dataRoot).changes()
            experienceTask = Task { [weak self] in
                for await _ in changes {
                    guard !Task.isCancelled else { return }
                    await self?.signalRefresh()
                }
            }
        }
        do {
            let paths = try await liveUpdatePaths()
            let normalized = Set(paths.map(\.standardizedFileURL))
            liveUpdateError = nil
            guard normalized != watchedPaths else { return true }
            watcher?.cancel()
            busTask?.cancel()
            watchedPaths = normalized
            let changes = StoreChangeBus.shared.changes()
            busTask = Task { [weak self] in
                for await change in changes where normalized.contains(change.path.standardizedFileURL) {
                    guard !Task.isCancelled else { return }
                    await self?.signalRefresh()
                }
            }
            watcher = await FileChangeWatcher.armed(paths: paths) { [weak self] _ in
                Task { await self?.signalRefresh() }
            }
            return true
        } catch {
            liveUpdateError = UserFacingError.message(error, action: "turn on Desk live updates")
            return false
        }
    }

}

extension DeskFacade {
    public nonisolated static func residentHour(dataRoot: URL) async throws -> StudioWanderLane.ThoughtReading? {
        guard await NativeCognitionRuntime.studioWanderIsInstalled(dataRoot: dataRoot) else { return nil }
        return try await StudioWanderLane.latestThought(dataRoot: dataRoot)
    }
}
