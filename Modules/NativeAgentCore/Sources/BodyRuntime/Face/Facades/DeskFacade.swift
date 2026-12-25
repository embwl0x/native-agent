import NativeAgentCore
import SenseCore
import MindCore
import DeskCore
import Foundation
import Observation
import PersistenceCore
import NativeAgentShared
// Blueprint: | `DeskFacade.swift` | Publish checked Desk board revisions and live updates; the face is told of each it did not itself ask for (`facePage`); a change of what waits on the user reads only the overview again |

@MainActor
@Observable
public final class DeskFacade {
    struct PageRead: BodySignal {}

    public nonisolated let dataRoot: URL
    public nonisolated let vetoHandler: PursuitVeto
    private nonisolated let waiting: WaitingList
    private nonisolated let bots: BotRunnerScheduler

    public private(set) var times: [OneClock.Time] = []
    public private(set) var timesFeedState: ClockFeedState?
    @ObservationIgnored private lazy var timesRead = LatestRead()

    public nonisolated init(dataRoot: URL, waiting: WaitingList, bots: BotRunnerScheduler) {
        self.dataRoot = dataRoot
        self.vetoHandler = PursuitVeto(dataRoot: dataRoot)
        self.waiting = waiting
        self.bots = bots
    }

    public nonisolated var store: DeskStore {
        DeskStore(dataRoot: dataRoot)
    }


    public var board: DeskBoardRead { page.board ?? DeskBoardRead() }
    public var paletteSearch: (items: [DeskItem], active: Set<String>, error: String?) {
        (page.items, Set(DeskPageContent.active(page.boardItems).map(\.handle)), page.deskUnavailable ?? liveUpdateError)
    }
    public private(set) var page = DeskPageSnapshot.empty
    public var faceItem: String? {
        didSet {
            faceSelectionRevision = UUID()
            if faceItem != oldValue { faceDidChange?() }
        }
    }
    @ObservationIgnored public private(set) var faceSelectionRevision = UUID()
    @ObservationIgnored var faceDidChange: (@MainActor () -> Void)?
    @ObservationIgnored private var faceAsks = 0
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
    @ObservationIgnored private var waitingTask: Task<Void, Never>?
    @ObservationIgnored private var overviewOwed = false
    @ObservationIgnored private var readingOverview = false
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

    func facePage() async -> DeskPageSnapshot {
        faceAsks += 1
        defer { faceAsks -= 1 }
        _ = await loadPage()
        return page
    }

    private nonisolated func readBoard() async -> (read: DeskBoardRead, circulation: DeskCirculation?) {
        var read = DeskBoardRead()
        read.revision = DeskStore.currentRevision
        let circulation: DeskCirculation?
        async let deskCirculation = store.readCirculation(at: Date())
        do {
            let loaded = try await deskCirculation
            read.deskState = loaded.state
            circulation = loaded
        } catch {
            circulation = nil
            read.deskError = Self.loadFailure(error)
        }
        do { read.agentJobs = .rows(try AgentJobStore(dataRoot: dataRoot).jobs()) }
        catch { read.agentJobs = .failed(error) }
        return (await overviewed(read), circulation)
    }

    @concurrent private nonisolated func overviewed(_ board: DeskBoardRead) async -> DeskBoardRead {
        var board = board
        let waiting = await self.waiting.current()
        var unavailable: [String] = []
        if let reason = board.deskError { unavailable.append("Desk: \(reason)") }
        if let reason = board.agentJobs.unavailableReason { unavailable.append("Jobs: \(reason)") }
        var experiences: [Experience] = []
        do { experiences = try await ExperienceStore.at(dataRoot).projection() }
        catch { unavailable.append("Experiences: \(Self.loadFailure(error))") }
        let named = unavailable.map { $0.prefix { $0 != ":" } }
        unavailable += waiting.face.unavailable.filter { gap in !named.contains(gap.prefix { $0 != ":" }) }
        board.waiting = waiting
        board.overview = WorkOverviewRead.project(board: board, waiting: waiting, experiences: experiences, unavailable: unavailable, now: Date())
        return board
    }

    private func overviewChanged() async {
        overviewOwed = true
        guard !readingOverview else { return }
        readingOverview = true
        defer { readingOverview = false }
        while overviewOwed, activeRefresh == nil, let board = page.board {
            overviewOwed = false
            let base = page.id, plan = page.plan
            let next = await overviewed(board)
            let out = await whatIsOut(next, plan: plan)
            guard page.id == base else { overviewOwed = true; continue }
            page = page.reading(next, out: out)
            faceDidChange?()
        }
    }

    deinit {
        watcher?.cancel()
        busTask?.cancel()
        experienceTask?.cancel()
        waitingTask?.cancel()
        clockTask?.cancel()
        activeRefresh?.task.cancel()
        queuedRefresh?.task.cancel()
        deadlineTask?.cancel()
    }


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
            DeskStore(dataRoot: dataRoot).opsPath,
            DeskStore(dataRoot: dataRoot).basePath,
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
        if overviewOwed { Task { await overviewChanged() } }
    }

    private func readRevision() async -> DeskPageSnapshot {
        await boardRead.read {
            await buildRevision()
        } publish: { snapshot in
            page = snapshot
            NotificationCenter.default.post(PageRead())
            if faceAsks == 0 { faceDidChange?() }
            deadlineTask?.cancel()
            deadlineTask = [snapshot.rows.deadline, snapshot.out.next].compactMap { $0 }.min().map { deadline in
                Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) }
                    catch { return }
                    await self?.signalRefresh()
                }
            }
        }
    }

    @concurrent nonisolated private func buildRevision() async -> DeskPageSnapshot {
        let bound = await bindLiveUpdates()
        let loaded = await readBoard()
        var snapshot = DeskPageSnapshot(read: loaded.read, boardItems: loaded.circulation?.boardItems)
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
        if let circulation = loaded.circulation {
            snapshot.plan = circulation.sequencingPlan(at: snapshot.now)
        }
        snapshot.rows = DeskPageContent.project(snapshot: snapshot, now: snapshot.now)
        snapshot.out = await whatIsOut(loaded.read, plan: snapshot.plan)
        return snapshot
    }

    @concurrent private nonisolated func whatIsOut(_ board: DeskBoardRead, plan: DeskSequencing.Plan) async -> WhatIsOut {
        WhatIsOut.read(board, plan: plan, dataRoot: dataRoot, at: Date())
    }

    public func signalRefresh() async { _ = await refresh() }

    private func bindLiveUpdates() async -> Bool {
        if waitingTask == nil {
            let changes = await waiting.changes()
            waitingTask = Task { [weak self] in
                for await _ in changes {
                    guard !Task.isCancelled else { return }
                    await self?.overviewChanged()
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
            let changes = await ExperienceStore.at(dataRoot).changes(emitInitial: false)
            experienceTask = Task { [weak self] in
                for await _ in changes {
                    guard !Task.isCancelled else { return }
                    await self?.overviewChanged()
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
