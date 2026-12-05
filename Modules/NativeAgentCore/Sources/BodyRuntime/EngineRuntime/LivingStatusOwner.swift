import Foundation
import DeskCore
import MacNerves
import NativeAgentShared
// Blueprint: | `LivingStatusOwner.swift` | Coalesce and publish living-status readings |

public actor LivingStatusOwner {
    public struct Reading: Equatable, Sendable {
        public var livingSnapshot: LivingStatusSnapshot?
        public var livingRefreshStatus: PanelRefreshStatus?
        public var livingWatchAvailability: LivingStatusFileWatch.Availability?
    }

    public private(set) var reading = Reading()
    private let latest = LatestRead()
    private var coalescer = LivingStatusRefreshCoalescer()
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

    public func refresh(view: CognitionViewFacade, desk: DeskFacade) async {
        guard coalescer.requestRefresh() else { return }
        repeat {
            _ = await latest.read({ await read(view: view, desk: desk) }, publish: { outcome in
                let previousSnapshot = reading.livingSnapshot
                let previousStatus = reading.livingRefreshStatus
                // A failed read keeps the last snapshot; with no mind running there is none, never the last mind's shown as current.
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
            guard !Task.isCancelled else { coalescer.cancel(); return }
        } while coalescer.completePass()
    }

    private func read(view: CognitionViewFacade, desk: DeskFacade) async
        -> (snapshot: LivingStatusSnapshot?, failed: [String]) {
        guard let organism = await view.organismSnapshot() else { return (nil, view.runtime == nil ? [] : ["Cognition"]) }
        let board = await desk.loadBoard()
        guard let overview = board.overview else { return (nil, ["Desk"]) }
        var failed = overview.unavailable.isEmpty ? [] : ["Desk"]
        let diary: DreamDiary?
        switch await view.latestDreamDiary() {
        case .success(let value): diary = value
        case .failure(let error): diary = nil; failed.append("Dream diary: " + error.localizedDescription)
        }
        let approvals: [ApprovalRecord]?
        do { approvals = try board.approvals.get() }
        catch { approvals = nil; failed.append("Approvals: " + error.localizedDescription) }
        guard failed.isEmpty, let diary, let approvals, let deskState = board.deskState else {
            return (nil, failed.isEmpty ? ["Desk"] : failed)
        }
        let now = Date()
        var activeDeskCount = 0
        var blockedDeskCount = 0
        for item in deskState.items where DeskState.isBoardItem(item) {
            if !item.status.isTerminal { activeDeskCount += 1 }
            if DeskSequencing.isActionableBlocked(item, now: now) { blockedDeskCount += 1 }
        }
        return (LivingStatusSnapshot.make(organism: organism,
            activeDeskCount: activeDeskCount,
            blockedDeskCount: blockedDeskCount,
            ownerWaiting: overview.needsYouCount,
            pendingApprovals: WorkOverviewRead.waitingApprovals(approvals).count,
            latestDream: diary.entries.first), [])
    }
}
