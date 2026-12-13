import Foundation
import NativeAgentShared
// Blueprint: | `TurnSummarySource.swift` | Reads the retained turn summary source and proof availability |

public enum TurnSummarySource {

    public static func visibleGroups(_ groups: [TurnTraceGroup]) -> [TurnTraceGroup] {
        let now = Date()
        guard groups.contains(where: { $0.lastAt > now }) else { return groups }
        var visible: [TurnTraceGroup] = []
        for group in groups {
            if group.lastAt <= now { visible.append(group) }
            else { visible += TurnTraceGrouping.group(group.events.filter { $0.ts <= now }) }
        }
        return visible.sorted { $0.startedAt == $1.startedAt ? $0.id > $1.id : $0.startedAt > $1.startedAt }
    }

    @concurrent public static func readNewGroups(root: URL, groups: [TurnTraceGroup], after: Int64?) async throws
        -> (groups: [TurnTraceGroup], lastSeq: Int64?, changed: Bool) {
        let now = Date()
        let calendar = TurnTracePersistLane.dayCalendar
        let today = calendar.startOfDay(for: now)
        guard let from = calendar.date(byAdding: .day, value: -1, to: today) else { throw CocoaError(.fileReadUnknown) }
        let read = try await TurnTraceReplayReader.read(.init(from: from, after: after ?? 0), root: root)
        guard read.isClean else { throw CocoaError(.fileReadCorruptFile) }
        let newEvents = read.events.filter { $0.turnId != "unknown" }
        let touched = Set(newEvents.map(\.turnId))
        var unchanged: [TurnTraceGroup] = []
        var old: [TurnTraceEvent] = []
        var changed = !newEvents.isEmpty
        for group in groups {
            if touched.contains(group.id) || group.startedAt < from {
                old += group.events.filter { $0.ts >= from }
                changed = true
            } else { unchanged.append(group) }
        }
        guard changed else { return (groups, read.lastSeq ?? after, false) }
        let rebuilding = old + newEvents
        let ordered = rebuilding.filter { $0.ts >= today } + rebuilding.filter { $0.ts < today }
        let next = (unchanged + TurnTraceGrouping.group(ordered)).sorted {
            $0.startedAt == $1.startedAt ? $0.id > $1.id : $0.startedAt > $1.startedAt
        }
        return (next, read.lastSeq ?? after, true)
    }
}
