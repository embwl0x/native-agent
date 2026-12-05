import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `TurnTraceThinkingReader.swift` | `TurnTraceThinkingReader`: Recorded model/turn counts in local day buckets |

public actor TurnTraceThinkingReader {
    public static let shared = TurnTraceThinkingReader()

    public struct Counts: Sendable {
        public let calls: Int
        public let turns: Int
    }
    public struct Snapshot: Sendable {
        public let today: Counts
        /// Today and the preceding six days, using the trace writer's calendar.
        public let week: Counts
    }
    private struct Day {
        var calls = 0
        var turns: Set<String> = []
    }

    private struct FileIdentity: Equatable {
        let device: Int32
        let inode: UInt64
    }

    private struct CachedWindow {
        let identity: FileIdentity
        let watermark: ExperienceStore.ThinkingWatermark?
        let timeZone: TimeZone
        let todayStart: Date
        let lastNow: Date
        let lastSeq: Int64
        let canIncrement: Bool
        let buckets: [Date: Day]
    }

    private var cache: [String: CachedWindow] = [:]

    private static func fileIdentity(for dataRoot: URL) -> FileIdentity? {
        let dbPath = dataRoot.appendingPathComponent("experiences/experiences.sqlite")
        guard case .present(let device, let inode, _, _, _, _, _)? = SnapshotTailOpLog.fileStamp(dbPath) else { return nil }
        return FileIdentity(device: device, inode: inode)
    }

    private static func snapshot(from buckets: [Date: Day], todayStart: Date, weekStart: Date) -> Snapshot {
        let today = buckets[todayStart] ?? Day()
        var weekCalls = 0
        var weekTurns: Set<String> = []
        for (day, counts) in buckets where day >= weekStart && day <= todayStart {
            weekCalls += counts.calls
            weekTurns.formUnion(counts.turns)
        }
        return Snapshot(today: Counts(calls: today.calls, turns: today.turns.count),
                        week: Counts(calls: weekCalls, turns: weekTurns.count))
    }

    private static func fold(_ details: [ExperienceStore.Detail], into buckets: inout [Date: Day], calendar: Calendar) throws {
        let events = details.compactMap(TurnTraceEvent.init(detail:))
        let unreadable = details.count - events.count
        guard unreadable == 0 else {
            throw PersistenceCoreError.ioFailure("Thinking counts have \(unreadable) unreadable model-call details.")
        }
        for event in events where event.turnId != "unknown" {
            try Task.checkCancellation()
            guard case .object(let payload) = event.payload else {
                throw PersistenceCoreError.ioFailure("Thinking counts have a model call without a readable payload.")
            }
            let purpose: String?
            switch payload["purpose"] {
            case .string(let value)?: purpose = value
            case nil, .null?: purpose = nil
            default: throw PersistenceCoreError.ioFailure("Thinking counts have a model call without a readable purpose.")
            }
            let day = calendar.startOfDay(for: event.ts)
            var counts = buckets[day] ?? Day()
            counts.calls += 1
            if purpose == "turn" { counts.turns.insert(event.turnId) }
            buckets[day] = counts
        }
    }

    public func read(dataRoot: URL, now: Date = Date()) async throws -> Snapshot {
        let calendar = TurnTracePersistLane.dayCalendar
        let todayStart = calendar.startOfDay(for: now)
        guard let weekStart = calendar.date(byAdding: .day, value: -6, to: todayStart) else {
            throw PersistenceCoreError.ioFailure("Thinking counts could not determine the week's day boundary.")
        }
        let lane = TurnTracePersistLane(dataRootOverride: dataRoot)
        let resolvedRoot = lane.resolvedDataRoot()
        let key = resolvedRoot.standardizedFileURL.path
        let store = ExperienceStore.at(resolvedRoot)
        let currentWatermark = await store.thinkingWatermark()
        if let cached = cache[key],
           cached.canIncrement,
           cached.timeZone == calendar.timeZone,
           cached.todayStart == todayStart,
           now >= cached.lastNow,
           let currentWatermark,
           cached.watermark == currentWatermark {
            return Self.snapshot(from: cached.buckets, todayStart: todayStart, weekStart: weekStart)
        }
        let preIdentity = Self.fileIdentity(for: resolvedRoot)
        var buckets: [Date: Day] = [:]
        let read: (details: [ExperienceStore.Detail], maxDetailSeq: Int64, hasFuture: Bool, watermark: ExperienceStore.ThinkingWatermark?)
        if let cached = cache[key],
           cached.canIncrement,
           cached.timeZone == calendar.timeZone,
           now >= cached.lastNow,
           todayStart >= cached.todayStart,
           let preIdentity,
           preIdentity == cached.identity {
            let after: Int64? = cached.lastSeq > 0 ? cached.lastSeq : nil
            let incremental = try await store.thinkingDetails(from: weekStart, through: now, after: after)
            if incremental.maxDetailSeq >= cached.lastSeq {
                buckets = cached.buckets.filter { $0.key >= weekStart }
                read = incremental
            } else {
                read = try await store.thinkingDetails(from: weekStart, through: now, after: nil)
            }
        } else {
            read = try await store.thinkingDetails(from: weekStart, through: now, after: nil)
        }
        try Self.fold(read.details, into: &buckets, calendar: calendar)
        if let postIdentity = Self.fileIdentity(for: resolvedRoot), preIdentity == nil || postIdentity == preIdentity {
            let shouldStore: Bool
            if let existing = cache[key] {
                shouldStore = now >= existing.lastNow || existing.identity != postIdentity || existing.timeZone != calendar.timeZone
            } else {
                shouldStore = true
            }
            if shouldStore {
                cache[key] = CachedWindow(
                    identity: postIdentity,
                    watermark: read.watermark,
                    timeZone: calendar.timeZone,
                    todayStart: todayStart,
                    lastNow: now,
                    lastSeq: read.maxDetailSeq,
                    canIncrement: !read.hasFuture,
                    buckets: buckets
                )
            }
        }
        return Self.snapshot(from: buckets, todayStart: todayStart, weekStart: weekStart)
    }
}
