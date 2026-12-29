import Foundation
import PersistenceCore
import NativeAgentShared
import DeskCore
// Blueprint: | `DeskPagePresentation.swift` | Desk page snapshots, measured activity, parking and next state deadline; stuck-reason words |
public struct DeskPageSnapshot: Sendable {
    public private(set) var id = UUID()
    public private(set) var board: DeskBoardRead?
    public var loaded: Bool { board != nil }
    public var items: [DeskItem] { board?.items ?? [] }
    public var boardItems: [DeskItem] { board?.boardItems ?? [] }
    public var deskUnavailable: String? { board?.deskError }
    public var generatedTs: String? { board?.deskState?.generatedTs }
    public var agentJobs: DeskLaneState<AgentJob> { board?.agentJobs ?? .rows([]) }
    public var overview: WorkOverview? { board?.overview }
    public var plan = DeskSequencing.Plan()
    public var now = Date.distantPast
    public var times: [OneClock.Time] = []
    public var nagConfig = DeskNagConfig()
    public var nagConfigError: String?
    public var botScheduleError: String?
    public var missedBots: [DeskMissedBot] = []
    public var timedBots: [DeskTimedBot] = []
    public var rows: DeskPageContent.Content = (.quiet, [], nil)
    public var out = WhatIsOut()

    func reading(_ board: DeskBoardRead, out: WhatIsOut) -> Self {
        var next = self
        (next.id, next.board, next.out) = (UUID(), board, out)
        return next
    }

    public static let empty = DeskPageSnapshot()
    public init(read: DeskBoardRead? = nil) { board = read }
}

public enum DeskPageContent {
    public typealias Content = (activity: DeskLiveActivityPresentation.State, parked: Set<String>, deadline: Date?)

    public static func active(_ items: [DeskItem]) -> [DeskItem] {
        DeskBoardLayout.activeItems(items)
    }

    public static func stuckReason(_ item: DeskItem, in items: [DeskItem]) -> String {
        if let raw = item.blockedReason?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty {
            return TodayWords.line(raw, limit: 96)
        }
        if let waiting = item.waitingOn?.trimmingCharacters(in: .whitespacesAndNewlines),
           !waiting.isEmpty {
            return "Waiting on \(TodayWords.line(waiting, limit: 60))."
        }
        let blockers = items.filter { item.blockedOn.contains($0.handle) && !$0.status.isTerminal }
        if !blockers.isEmpty {
            return "Blocked on " + blockers.map { "desk.\($0.alias)" }.joined(separator: ", ") + "."
        }
        if let note = item.notes.last?.text.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
            return "Last note: \(TodayWords.line(note, limit: 96))"
        }
        return "Blocked, with no reason written down."
    }

    static func project(_ loaded: DeskPageSnapshot) -> Content {
        guard let board = loaded.board else { return (.quiet, [], nil) }
        let items = board.boardItems, presentationNow = loaded.now
        var parked: Set<String> = []
        var parkingExpiry: Date?
        if board.deskError == nil, case .rows = board.agentJobs {
            for item in DeskBoardLayout.activeItems(items) where item.parent == nil {
                let live = !board.movement.live.isEmpty && !board.movement.live.isDisjoint(with: DeskParking.subtreeHandles(item.handle, in: loaded.plan.children))
                let parking = DeskParking.parking(item, plan: loaded.plan, live: live, now: presentationNow)
                if parking.parked { parked.insert(item.handle) }
                if let boundary = parking.boundary, boundary > presentationNow {
                    parkingExpiry = min(parkingExpiry ?? boundary, boundary)
                }
            }
        }
        let activity = DeskLiveActivityPresentation.make(board, plan: loaded.plan, now: presentationNow)
        let movementExpiry = loaded.agentJobs.items.filter { $0.state == .working }.map {
            $0.updatedAt.addingTimeInterval(DeskActivityState.movementWindow)
        }.filter { $0 > presentationNow }.min()
        let muteExpiry = loaded.nagConfigError == nil && loaded.nagConfig.mutedUntil != DeskNagConfig.indefiniteMuteSentinel
            ? loaded.nagConfig.muteEnd : nil
        let nowExpiry = items.filter { $0.status == .now }.compactMap {
            NativeTimestampFormat.parseOptionalISO8601FractionalFirst($0.updatedAt)?.addingTimeInterval(DeskActivityState.movementWindow)
        }.filter { $0 > presentationNow }.min()
        let deadline = [activity.nextRefreshAt, movementExpiry, loaded.plan.nextDeferBoundary, muteExpiry, nowExpiry, parkingExpiry]
            .compactMap { $0 }.filter { $0 > presentationNow }.min()
        return (activity, parked, deadline)
    }
}
