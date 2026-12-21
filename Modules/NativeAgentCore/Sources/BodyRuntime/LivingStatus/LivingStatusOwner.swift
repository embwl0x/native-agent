import Foundation
import DeskCore
import MacNerves
import NativeAgentShared
// Blueprint: | `LivingStatusOwner.swift` | Coalesce living readings and skip repeated Desk counts and failures |

public actor LivingStatusOwner {
    public struct Reading: Equatable, Sendable {
        public var livingSnapshot: LivingStatusSnapshot?
        public var livingRefreshStatus: PanelRefreshStatus?
        public var livingWatchAvailability: LivingStatusFileWatch.Availability?
    }

    public private(set) var reading = Reading()
    private let latest = LatestRead()
    private var coalescer = LivingStatusRefreshCoalescer()
    private var lastDesk: DeskReading?
    private var listeners: [UUID: AsyncStream<Void>.Continuation] = [:]

    public init() {}

    isolated deinit { for listener in listeners.values { listener.finish() } }

    public func changes() -> AsyncStream<Void> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        listeners[id] = continuation
        continuation.yield()
        continuation.onTermination = { [weak self] _ in Task { await self?.removeListener(id) } }
        return stream
    }

    private func removeListener(_ id: UUID) { listeners.removeValue(forKey: id) }
    private func changed() { for listener in listeners.values { listener.yield() } }

    public func watchAvailability(_ availability: LivingStatusFileWatch.Availability) {
        guard reading.livingWatchAvailability != availability else { return }
        reading.livingWatchAvailability = availability
        changed()
    }

    public func refresh(view: CognitionViewFacade, desk: DeskFacade, deskOnly: Bool = false) async {
        guard !Task.isCancelled else { return }
        if !deskOnly { lastDesk = nil }
        guard coalescer.requestRefresh() else { return }
        repeat {
            _ = await latest.read({ await read(view: view, desk: desk) }, publish: { outcome in
                guard let outcome else { return }
                let previousSnapshot = reading.livingSnapshot
                let previousStatus = reading.livingRefreshStatus
                if outcome.snapshot != nil || outcome.failed.isEmpty { reading.livingSnapshot = outcome.snapshot }
                let now = Date()
                reading.livingRefreshStatus = PanelRefreshStatus(lastAttemptAt: now,
                    lastSuccessAt: outcome.failed.isEmpty ? now : reading.livingRefreshStatus?.lastSuccessAt, failedEndpoints: outcome.failed)
                if previousSnapshot != reading.livingSnapshot
                    || previousStatus?.failedEndpoints != outcome.failed
                    || previousStatus == nil {
                    changed()
                }
            })
            guard !Task.isCancelled else { lastDesk = nil; coalescer.cancel(); return }
        } while coalescer.completePass()
    }

    private struct DeskReading: Equatable {
        var active = 0, blocked = 0, waiting = 0, approvals = 0
        var failed: [String] = []

        init(page: DeskPageSnapshot, issue: String?) {
            if let issue { failed.append("Desk live updates: " + issue) }
            guard let board = page.board, let overview = board.overview else { failed.append("Desk"); return }
            if board.deskState == nil || !overview.unavailable.isEmpty { failed.append("Desk") }
            do { approvals = WorkOverviewRead.waitingApprovals(try board.approvals.get()).count }
            catch { failed.append("Approvals: " + error.localizedDescription) }
            guard failed.isEmpty else { return }
            waiting = overview.needsYouCount
            let now = Date()
            for item in page.boardItems {
                if !item.status.isTerminal { active += 1 }
                if DeskSequencing.isActionableBlocked(item, now: now) { blocked += 1 }
            }
        }
    }

    @MainActor private static func published(_ desk: DeskFacade) async -> (DeskPageSnapshot, String?) {
        if !desk.page.loaded { _ = await desk.loadPage() }
        return (desk.page, desk.liveUpdateError)
    }

    private func read(view: CognitionViewFacade, desk: DeskFacade) async
        -> (snapshot: LivingStatusSnapshot?, failed: [String])? {
        guard view.runtime != nil else { return (nil, []) }
        let (page, issue) = await Self.published(desk)
        guard !Task.isCancelled else { return nil }
        let next = DeskReading(page: page, issue: issue)
        guard next != lastDesk else { return nil }
        lastDesk = next
        guard let organism = await view.organismSnapshot() else { return (nil, view.runtime == nil ? [] : ["Cognition"]) }
        var failed = next.failed
        let diary: DreamDiary.Reading?
        switch await view.latestDreamDiary() {
        case .success(let value): diary = value
        case .failure(let error): diary = nil; failed.append("Dream diary: " + error.localizedDescription)
        }
        guard failed.isEmpty, let diary else { return (nil, failed) }
        return (LivingStatusSnapshot.make(organism: organism,
            activeDeskCount: next.active, blockedDeskCount: next.blocked,
            ownerWaiting: next.waiting, pendingApprovals: next.approvals,
            latestDream: diary), [])
    }
}
