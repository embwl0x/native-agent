import Foundation
import PersistenceCore
import NativeAgentShared
import DeskCore
import OSLog
// Blueprint: | `DeskPagePresentation.swift` | Desk page snapshots, measured activity, parking and next state deadline; stuck-reason words |
public struct DeskPageSnapshot: Sendable {
    public private(set) var id = UUID()
    public private(set) var board: DeskBoardRead?
    public var loaded: Bool { board != nil }
    public var items: [DeskItem] { board?.items ?? [] }
    public private(set) var boardItems: [DeskItem] = []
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
    public init() {}

    public init(read: DeskBoardRead, boardItems: [DeskItem]? = nil) {
        board = read
        self.boardItems = boardItems ?? read.deskState?.board.items ?? []
    }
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

    static func project(snapshot loaded: DeskPageSnapshot, now presentationNow: Date) -> Content {
        let movement = DeskMovementPresentation.movement(loaded.agentJobs.items, on: loaded.board?.deskState)
        let items = loaded.boardItems
        var parked: Set<String> = []
        var parkingExpiry: Date?
        if let board = loaded.board, board.deskError == nil, case .rows = board.agentJobs {
            for item in DeskBoardLayout.activeItems(items) where item.parent == nil {
                let live = !movement.live.isEmpty && !movement.live.isDisjoint(with: DeskParking.subtreeHandles(item.handle, in: loaded.plan.children))
                let parking = DeskParking.parking(item, plan: loaded.plan, live: live, now: presentationNow)
                if parking.parked { parked.insert(item.handle) }
                if let boundary = parking.boundary, boundary > presentationNow {
                    parkingExpiry = min(parkingExpiry ?? boundary, boundary)
                }
            }
        }
        let lane: DeskLaneState<DeskItem> = loaded.deskUnavailable.map { .unavailable($0) } ?? .rows(items)
        let activity = DeskLiveActivityPresentation.make(deskItems: lane, jobs: loaded.agentJobs,
                                                        evidence: movement.evidence,
                                                        generatedTs: loaded.generatedTs, now: presentationNow)
        let movementExpiry = loaded.agentJobs.items.filter { $0.state == .working }.map {
            $0.updatedAt.addingTimeInterval(DeskActivityState.movementWindow)
        }.filter { $0 > presentationNow }.min()
        let deferExpiry = DeskCirculation.nextDeferBoundary(in: loaded.items, after: presentationNow)
        let muteExpiry = loaded.nagConfigError == nil && loaded.nagConfig.mutedUntil != DeskNagConfig.indefiniteMuteSentinel
            ? loaded.nagConfig.muteEnd : nil
        let nowExpiry = items.filter { $0.status == .now }.compactMap {
            NativeTimestampFormat.parseOptionalISO8601FractionalFirst($0.updatedAt)?.addingTimeInterval(DeskActivityState.movementWindow)
        }.filter { $0 > presentationNow }.min()
        let deadline = [activity.nextRefreshAt, movementExpiry, deferExpiry, muteExpiry, nowExpiry, parkingExpiry]
            .compactMap { $0 }.filter { $0 > presentationNow }.min()
        return (activity, parked, deadline)
    }
}
