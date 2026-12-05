import PersistenceCore
import NativeAgentShared
import Darwin
import Foundation
import NativeAgentCore
import Synchronization
// Blueprint: | `DeskLiveStateMemo.swift` | Replay memo keyed by the canonical feed stamp |
/// Key replay on the ops path and both files’ stat identities; serve hits only under the ops flock.
/// Memoization skips decoding, preserving lock ordering and compaction isolation.
actor DeskLiveStateMemo {
    typealias FeedStamp = SnapshotTailOpLog.FeedStamp
    /// Bound retained roots so a long-lived process visiting temporary roots cannot grow the map indefinitely.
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
        var boardPlan: CachedPlan?
    }
    private struct Entry: Sendable {
        let stamp: FeedStamp
        let state: DeskState
        var derived: Derived?
    }
    private var entries: [String: Entry] = [:]
    private var order: [String] = []
    func lookup(key: String, stamp: FeedStamp?) -> DeskState? {
        guard let stamp, let entry = entries[key], entry.stamp == stamp else {
            return nil
        }
        return entry.state
    }
    func lookupCirculation(key: String, stamp: FeedStamp?, lifeID: String, now: Date, timeZoneID: String) -> DeskCirculation? {
        guard let stamp, var entry = entries[key], entry.stamp == stamp,
              var derived = entry.derived, derived.lifeID == lifeID else {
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
            derived.plan = active
            entry.derived = derived
            entries[key] = entry
        }
        return DeskCirculation(
            state: derived.state, boardItems: derived.boardItems, boardCountSummary: derived.boardCountSummary,
            plan: active.plan,
            stamp: entry.stamp, lifeID: derived.lifeID,
            computedAt: active.computedAt, nextDeferBoundary: active.nextDeferBoundary, timeZoneID: active.timeZoneID
        )
    }
    func lookupBoardPlan(
        key: String,
        stamp: FeedStamp,
        lifeID: String,
        now: Date,
        timeZoneID: String
    ) -> DeskSequencing.Plan? {
        guard var entry = entries[key], entry.stamp == stamp,
              var derived = entry.derived, derived.lifeID == lifeID else {
            return nil
        }
        if let cached = derived.boardPlan, cached.matches(now: now, timeZoneID: timeZoneID) {
            return cached.plan
        }
        let plan = DeskSequencing.compute(DeskState(items: derived.boardItems, generatedTs: ""), now: now)
        derived.boardPlan = CachedPlan(
            computedAt: now,
            nextDeferBoundary: DeskCirculation.nextDeferBoundary(in: derived.boardItems, after: now),
            timeZoneID: timeZoneID,
            plan: plan
        )
        entry.derived = derived
        entries[key] = entry
        return plan
    }
    func store(key: String, stamp: FeedStamp, state: DeskState) {
        let kept = entries[key]?.stamp == stamp ? entries[key]?.derived : nil
        touchOrder(key)
        entries[key] = Entry(stamp: stamp, state: state, derived: kept)
    }
    func storeCirculation(
        key: String,
        stamp: FeedStamp,
        raw: DeskState,
        lifeID: String,
        state: DeskState,
        now: Date,
        timeZoneID: String
    ) -> DeskCirculation {
        let built = DeskCirculation.build(state: state, stamp: stamp, lifeID: lifeID, now: now, timeZoneID: timeZoneID)
        let derived = Derived(
            lifeID: lifeID, state: built.state, boardItems: built.boardItems,
            boardCountSummary: built.boardCountSummary,
            plan: CachedPlan(
                computedAt: built.computedAt, nextDeferBoundary: built.nextDeferBoundary,
                timeZoneID: built.timeZoneID, plan: built.plan
            ),
            boardPlan: nil
        )
        touchOrder(key)
        entries[key] = Entry(stamp: stamp, state: raw, derived: derived)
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
    package let stamp: SnapshotTailOpLog.FeedStamp?
    package let lifeID: String
    package let computedAt: Date
    package let nextDeferBoundary: Date?
    package let timeZoneID: String

    package func planValid(at now: Date, timeZoneID: String = TimeZone.current.identifier) -> Bool {
        timeZoneID == self.timeZoneID && now >= computedAt && (nextDeferBoundary.map { now < $0 } ?? true)
    }

    package func sequencingPlan(at now: Date, timeZoneID: String = TimeZone.current.identifier) -> DeskSequencing.Plan {
        planValid(at: now, timeZoneID: timeZoneID) ? plan : DeskSequencing.compute(state, now: now)
    }

    static func nextDeferBoundary(in items: [DeskItem], after now: Date) -> Date? {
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
        stamp: SnapshotTailOpLog.FeedStamp?,
        lifeID: String,
        now: Date,
        timeZoneID: String
    ) -> DeskCirculation {
        let boardItems = state.items.filter(DeskState.isBoardItem)
        let plan = DeskSequencing.compute(state, now: now)
        let boundary = nextDeferBoundary(in: state.items, after: now)
        return DeskCirculation(
            state: state, boardItems: boardItems, boardCountSummary: state.boardCountSummary,
            plan: plan,
            stamp: stamp, lifeID: lifeID,
            computedAt: now, nextDeferBoundary: boundary, timeZoneID: timeZoneID
        )
    }
}
