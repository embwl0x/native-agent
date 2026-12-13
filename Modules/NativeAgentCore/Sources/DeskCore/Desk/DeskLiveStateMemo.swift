import PersistenceCore
import NativeAgentShared
import Darwin
import Foundation
import NativeAgentCore
import Synchronization
// Blueprint: | `DeskLiveStateMemo.swift` | Replay memo keyed by the canonical feed stamp |
actor DeskLiveStateMemo {
    typealias FeedStamp = SnapshotTailOpLog.FeedStamp
    static let maxEntries = 8
    private struct CachedPlan: Sendable {
        let computedAt: Date
        let nextDeferBoundary: Date?
        let timeZoneID: String
        let plan: DeskSequencing.Plan

        func matches(now: Date, timeZoneID: String) -> Bool {
            timeZoneID == self.timeZoneID && now >= computedAt && (nextDeferBoundary.map { now < $0 } ?? true)
        }
    }
    private struct Derived: Sendable {
        let lifeID: String
        let state: DeskState
        let boardItems: [DeskItem]
        let boardCountSummary: String
        var plan: CachedPlan
    }
    private struct Entry: Sendable {
        let stamp: FeedStamp
        let state: DeskState
        var derived: Derived?
    }
    private var entries: [String: Entry] = [:]
    private var order: [String] = []
    private var inFlight: [String: (gate: LatestRead, count: Int)] = [:]

    func reading<Value: Sendable>(
        key: String, _ load: @Sendable (LatestRead.Ticket) async throws -> Value
    ) async rethrows -> Value {
        let gate = inFlight[key]?.gate ?? LatestRead()
        inFlight[key] = (gate, (inFlight[key]?.count ?? 0) + 1)
        let ticket = gate.begin()
        defer {
            gate.retire(ticket)
            if let active = inFlight[key], active.count > 1 {
                inFlight[key] = (gate, active.count - 1)
            } else {
                inFlight[key] = nil
            }
        }
        return try await load(ticket)
    }

    func lookup(key: String, stamp: FeedStamp?) -> DeskState? {
        guard let stamp, let entry = entries[key], entry.stamp == stamp else {
            return nil
        }
        return entry.state
    }
    func lookupCirculation(
        key: String, ticket: LatestRead.Ticket, stamp: FeedStamp, lifeID: String, now: Date, timeZoneID: String,
        isCurrent: @Sendable () -> Bool
    ) -> DeskCirculation? {
        guard var entry = entries[key], entry.stamp == stamp, var derived = entry.derived, derived.lifeID == lifeID else {
            return nil
        }
        let active: CachedPlan
        if derived.plan.matches(now: now, timeZoneID: timeZoneID) {
            active = derived.plan
        } else {
            active = CachedPlan(
                computedAt: now,
                nextDeferBoundary: DeskCirculation.nextDeferBoundary(in: derived.state.items, after: now),
                timeZoneID: timeZoneID,
                plan: DeskSequencing.compute(derived.state, now: now)
            )
            if let gate = inFlight[key]?.gate, isCurrent() {
                gate.publish(ticket) {
                    derived.plan = active
                    entry.derived = derived
                    entries[key] = entry
                }
            }
        }
        return DeskCirculation(
            state: derived.state, boardItems: derived.boardItems, boardCountSummary: derived.boardCountSummary,
            plan: active.plan,
            computedAt: active.computedAt, nextDeferBoundary: active.nextDeferBoundary, timeZoneID: active.timeZoneID
        )
    }
    func store(key: String, ticket: LatestRead.Ticket, stamp: FeedStamp, state: DeskState, isCurrent: @Sendable () -> Bool) {
        guard let gate = inFlight[key]?.gate, isCurrent() else { return }
        gate.publish(ticket) {
            let kept = entries[key]?.stamp == stamp ? entries[key]?.derived : nil
            touchOrder(key)
            entries[key] = Entry(stamp: stamp, state: state, derived: kept)
        }
    }
    func storeCirculation(
        key: String,
        ticket: LatestRead.Ticket,
        stamp: FeedStamp,
        raw: DeskState,
        lifeID: String,
        state: DeskState,
        now: Date,
        timeZoneID: String,
        isCurrent: @Sendable () -> Bool
    ) -> DeskCirculation {
        let built = DeskCirculation.build(state: state, now: now, timeZoneID: timeZoneID)
        guard let gate = inFlight[key]?.gate, isCurrent() else { return built }
        gate.publish(ticket) {
            let derived = Derived(
                lifeID: lifeID, state: built.state, boardItems: built.boardItems,
                boardCountSummary: built.boardCountSummary,
                plan: CachedPlan(
                    computedAt: built.computedAt, nextDeferBoundary: built.nextDeferBoundary,
                    timeZoneID: built.timeZoneID, plan: built.plan
                )
            )
            touchOrder(key)
            entries[key] = Entry(stamp: stamp, state: raw, derived: derived)
        }
        return built
    }
    private func touchOrder(_ key: String) {
        if entries[key] == nil {
            order.append(key)
            while order.count > Self.maxEntries, let oldest = order.first {
                order.removeFirst()
                entries[oldest] = nil
            }
        }
    }
}

public struct DeskCirculation: Sendable {
    public let state: DeskState
    public let boardItems: [DeskItem]
    public let boardCountSummary: String
    public let plan: DeskSequencing.Plan
    package let computedAt: Date
    package let nextDeferBoundary: Date?
    package let timeZoneID: String

    package func planValid(at now: Date, timeZoneID: String = TimeZone.current.identifier) -> Bool {
        timeZoneID == self.timeZoneID && now >= computedAt && (nextDeferBoundary.map { now < $0 } ?? true)
    }

    package func sequencingPlan(at now: Date, timeZoneID: String = TimeZone.current.identifier) -> DeskSequencing.Plan {
        planValid(at: now, timeZoneID: timeZoneID) ? plan : DeskSequencing.compute(state, now: now)
    }

    package static func nextDeferBoundary(in items: [DeskItem], after now: Date) -> Date? {
        var earliest: Date?
        for item in items {
            guard let raw = item.deferUntil?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty, let until = DeskSequencing.parseDeferStamp(raw), until > now else { continue }
            if let current = earliest {
                if until < current { earliest = until }
            } else {
                earliest = until
            }
        }
        return earliest
    }

    static func build(
        state: DeskState,
        now: Date,
        timeZoneID: String
    ) -> DeskCirculation {
        let boardItems = state.items.filter(DeskState.isBoardItem)
        let plan = DeskSequencing.compute(state, now: now)
        let boundary = nextDeferBoundary(in: state.items, after: now)
        return DeskCirculation(
            state: state, boardItems: boardItems, boardCountSummary: state.boardCountSummary,
            plan: plan,
            computedAt: now, nextDeferBoundary: boundary, timeZoneID: timeZoneID
        )
    }
}
