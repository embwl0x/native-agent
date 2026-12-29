import Foundation
import PersistenceCore
import NativeAgentShared
import DeskCore
// Blueprint: | `DeskActivityPresentation.swift` | Desk availability, movement and expiry; one evidence per item from all of its jobs: a question first, then movement, a wait, an unjudged ending |
public enum DeskLaneState<Row: Sendable>: Sendable {
    case unavailable(String)
    case rows([Row])
    public static var maxReasonChars: Int { 240 }
    public static func boundedReason(_ reason: String) -> String {
        String(reason.prefix(maxReasonChars))
    }
    public var items: [Row] {
        if case .rows(let rows) = self { return rows }
        return []
    }
    public var unavailableReason: String? {
        if case .unavailable(let reason) = self { return reason }
        return nil
    }
    public static func failed(_ error: any Error) -> DeskLaneState {
        .unavailable(boundedReason("\(error)"))
    }
}
public struct DeskMovementPresentation: Sendable {
    let evidence: [String: DeskExecutionEvidence]
    let live: Set<String>
    let handles: [String: String]

    init(_ jobs: [AgentJob], items: [DeskItem]) {
        guard jobs.contains(where: { $0.desk != nil }) else {
            self.evidence = [:]; self.live = []; self.handles = [:]
            return
        }
        var index: [String: String?] = [:]
        func indexName(_ name: String, for handle: String) {
            guard !name.isEmpty else { return }
            index.updateValue(index[name] == nil ? handle : nil, forKey: name)
        }
        for item in items {
            indexName(item.handle, for: item.handle)
            if item.alias != item.handle { indexName(item.alias, for: item.handle) }
        }
        var best: [String: AgentJob] = [:], live: Set<String> = [], handles: [String: String] = [:]
        for job in jobs {
            guard let raw = job.desk else { continue }
            let handle = handles[raw] ?? index[DeskState.reference(raw), default: nil] ?? raw
            handles[raw] = handle
            if !job.state.isTerminal { live.insert(handle) }
            if let prior = best[handle], (Self.weight(prior), prior.updatedAt) >= (Self.weight(job), job.updatedAt) { continue }
            best[handle] = job
        }
        self.evidence = best.mapValues { Self.evidence(of: $0) }
        self.live = live
        self.handles = handles
    }

    private static func weight(_ job: AgentJob) -> Int {
        switch job.state {
        case .needsYou where !job.isContinuing: 4
        case .needsYou: 3
        case .working: job.moving ? 3 : 2
        default: job.judgment == nil ? 1 : 0
        }
    }

    public static func evidence(of job: AgentJob) -> DeskExecutionEvidence {
        let at = NativeTimestampFormat.fractionalZulu(job.updatedAt)
        let status = switch job.state {
        case .working: job.awaitingArrival ? (job.codexWait?.rawValue ?? "unconfirmed") : job.codexWait?.rawValue ?? "running"
        case .needsYou: job.isContinuing ? "running" : "blocked_on_approval"
        default: job.judgment == nil ? "returned" : job.state.rawValue
        }
        return DeskExecutionEvidence(deskHandle: job.desk, status: status, updatedAt: at, lastMovementAt: job.moving ? at : nil)
    }
    public static func activity(_ item: DeskItem, evidence: DeskExecutionEvidence?, deferred: Bool? = nil, now: Date) -> DeskActivityState {
        DeskActivityState.item(status: item.status.rawValue, kind: item.kind.rawValue,
            deferred: deferred ?? DeskSequencing.isDeferred(item, now: now), updatedAt: item.updatedAt, evidence: evidence, now: now)
    }
}
public enum DeskLiveActivityPresentation {
    public static let defaultActiveWindow: TimeInterval = DeskActivityState.movementWindow
    public static let staleAfter: TimeInterval = 5 * 60
    private static let boundaryEpsilon: TimeInterval = 0.001
    public struct Content: Sendable, Equatable {
        public let isStale: Bool
        public let nextRefreshAt: Date?
    }
    public enum State: Sendable, Equatable {
        case unavailable(String)
        case quiet
        case rows(Content)
        public var nextRefreshAt: Date? {
            guard case .rows(let content) = self else { return nil }
            return content.nextRefreshAt
        }
    }
    static func make(_ board: DeskBoardRead, plan: DeskSequencing.Plan, now: Date) -> State {
        if let reason = board.deskError ?? board.agentJobs.unavailableReason { return .unavailable(reason) }
        var moving = false, deadline: Date?
        for item in board.boardItems where !item.requiresOwnerInput {
            let evidence = board.movement.evidence[item.handle]
            let deferred = plan.byHandle[item.handle]?.isDeferred
            guard DeskMovementPresentation.activity(item, evidence: evidence, deferred: deferred, now: now) == .working,
                  let updated = NativeTimestampFormat.parseOptionalISO8601FractionalFirst(evidence?.lastMovementAt),
                  max(0, now.timeIntervalSince(updated)) <= defaultActiveWindow else { continue }
            moving = true
            let expiry = updated.addingTimeInterval(defaultActiveWindow)
            if expiry > now { deadline = min(deadline ?? expiry, expiry) }
        }
        guard moving else { return .quiet }
        guard let stamp = board.deskState?.generatedTs, let generatedAt = DeskPage.parseTimestamp(stamp) else {
            return .unavailable("The Desk snapshot has no readable generated timestamp.")
        }
        let stale = max(0, now.timeIntervalSince(generatedAt)) > staleAfter
        let boundary = generatedAt.addingTimeInterval(staleAfter + boundaryEpsilon)
        if !stale, boundary > now { deadline = min(deadline ?? boundary, boundary) }
        return .rows(Content(isStale: stale, nextRefreshAt: deadline))
    }
}
