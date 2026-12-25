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
public enum DeskMovementPresentation {
    public static func evidence(_ jobs: [AgentJob], on desk: DeskState?) -> [String: DeskExecutionEvidence] {
        movement(jobs, on: desk).evidence
    }

    static func movement(_ jobs: [AgentJob], on desk: DeskState?) -> (evidence: [String: DeskExecutionEvidence], live: Set<String>) {
        var best: [String: AgentJob] = [:], live: Set<String> = []
        for job in jobs {
            guard let handle = handle(of: job, on: desk) else { continue }
            if !job.state.isTerminal { live.insert(handle) }
            if let prior = best[handle], (weight(prior), prior.updatedAt) >= (weight(job), job.updatedAt) { continue }
            best[handle] = job
        }
        return (best.mapValues { evidence(of: $0) }, live)
    }

    static func handle(of job: AgentJob, on desk: DeskState?) -> String? {
        guard let desk else { return job.desk }
        return desk.handle(of: job)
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
        case .working: job.codexWait?.rawValue ?? "running"
        case .needsYou: job.isContinuing ? "running" : "blocked_on_approval"
        default: job.judgment == nil ? "returned" : job.state.rawValue
        }
        return DeskExecutionEvidence(deskHandle: job.desk, status: status, updatedAt: at, lastMovementAt: job.moving ? at : nil)
    }
    public static func activity(_ item: DeskItem, evidence: DeskExecutionEvidence?, now: Date) -> DeskActivityState {
        DeskActivityState.item(status: item.status.rawValue, kind: item.kind.rawValue,
            deferred: DeskSequencing.isDeferred(item, now: now), updatedAt: item.updatedAt, evidence: evidence, now: now)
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
    public static func make(
        deskItems: DeskLaneState<DeskItem>,
        jobs: DeskLaneState<AgentJob>,
        evidence: [String: DeskExecutionEvidence],
        generatedTs: String?,
        now: Date,
        activeWindow: TimeInterval = defaultActiveWindow,
        staleLimit: TimeInterval = staleAfter
    ) -> State {
        if let reason = deskItems.unavailableReason {
            return .unavailable(reason)
        }
        if let reason = jobs.unavailableReason {
            return .unavailable(reason)
        }
        let window = max(0, activeWindow)
        let moving = deskItems.items.compactMap { item -> Date? in
            guard !item.requiresOwnerInput,
                  DeskMovementPresentation.activity(item, evidence: evidence[item.handle], now: now) == .working,
                  let updated = NativeTimestampFormat.parseOptionalISO8601FractionalFirst(evidence[item.handle]?.lastMovementAt)
            else { return nil }
            return max(0, now.timeIntervalSince(updated)) <= window ? updated : nil
        }
        guard !moving.isEmpty else { return .quiet }
        guard let generatedTs,
              let generatedAt = DeskPage.parseTimestamp(generatedTs)
        else {
            return .unavailable("The Desk snapshot has no readable generated timestamp.")
        }
        let limit = max(0, staleLimit)
        let stale = max(0, now.timeIntervalSince(generatedAt)) > limit
        var boundaries = moving.compactMap { updated -> Date? in
            let expiry = updated.addingTimeInterval(window)
            return expiry > now ? expiry : nil
        }
        if !stale {
            let staleBoundary = generatedAt.addingTimeInterval(limit + boundaryEpsilon)
            if staleBoundary > now { boundaries.append(staleBoundary) }
        }
        return .rows(Content(isStale: stale, nextRefreshAt: boundaries.min()))
    }
}
