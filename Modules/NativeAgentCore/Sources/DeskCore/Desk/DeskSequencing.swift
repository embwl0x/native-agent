import NativeAgentShared
import Foundation
import PersistenceCore

// Blueprint: | `DeskSequencing.swift` | `DeskSequencing.compute`: blockedness derives from edges without unblocking writes |

let deskMaxGraphDepth = 512

public enum DeskSequencing {

    public struct ItemPlan: Sendable, Equatable {
        public var handle: String
        public var effectiveBlockers: [String]
        public var isDeferred: Bool
        public var isReady: Bool
        public var blockedByCycle: Bool
        public var doneCount: Int
        public var totalCount: Int

        public init(
            handle: String,
            effectiveBlockers: [String] = [],
            isDeferred: Bool = false,
            isReady: Bool = false,
            blockedByCycle: Bool = false,
            doneCount: Int = 0,
            totalCount: Int = 0
        ) {
            self.handle = handle
            self.effectiveBlockers = effectiveBlockers
            self.isDeferred = isDeferred
            self.isReady = isReady
            self.blockedByCycle = blockedByCycle
            self.doneCount = doneCount
            self.totalCount = totalCount
        }
    }

    public struct Plan: Sendable, Equatable {
        public var byHandle: [String: ItemPlan]
        public var children: [String?: [DeskItem]]
        public var nextUp: [String]

        public init(byHandle: [String: ItemPlan] = [:], nextUp: [String] = [], children: [String?: [DeskItem]] = [:]) {
            self.byHandle = byHandle
            self.nextUp = nextUp
            self.children = children
        }

        package func nextUp(in items: [DeskItem]) -> [String] {
            DeskSequencing.nextUp(in: items, plans: byHandle)
        }
    }

    public static let nextUpCap = 5

    static func statusRank(_ status: DeskStatus) -> Int {
        switch status {
        case .now: return 0
        case .next: return 1
        case .flag: return 2
        case .todo: return 3
        case .watch: return 4
        default: return 5
        }
    }

    public static func isDeferred(_ item: DeskItem, now: Date) -> Bool {
        guard let raw = item.deferUntil?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              let until = parseDeferStamp(raw) else { return false }
        return until > now
    }

    public static func isActionableBlocked(_ item: DeskItem, now: Date) -> Bool {
        item.status == .blocked && !item.requiresOwnerInput && !isDeferred(item, now: now)
    }

    public static func parseDeferStamp(_ raw: String) -> Date? {
        DeskClock.parseDay(raw) ?? DeskClock.parseISO(raw)
    }

    public static func deferDisplayDay(_ raw: String) -> String? {
        DeskClock.normalizedDay(raw.trimmingCharacters(in: .whitespacesAndNewlines))
    }


    public static func compute(_ state: DeskState, now: Date = Date()) -> Plan {
        let items = state.items
        let children = Dictionary(grouping: items, by: \.parent)
        var byHandle: [String: DeskItem] = [:]
        byHandle.reserveCapacity(items.count)
        for item in items { byHandle[item.handle] = item }

        func blocks(_ handle: String) -> Bool {
            if handle.hasPrefix("exp:") { return true }
            guard let item = byHandle[handle] else { return false }
            return !item.status.isTerminal
        }

        var effectiveBlockers: [String: [String]] = [:]
        var deferred: [String: Bool] = [:]
        for item in items {
            effectiveBlockers[item.handle] = item.blockedOn.filter { $0 != item.handle && blocks($0) }
            deferred[item.handle] = isDeferred(item, now: now)
        }

        var needs: [String: [String]] = [:]
        for item in items {
            needs[item.handle] = (effectiveBlockers[item.handle] ?? []).filter { !$0.hasPrefix("exp:") }
                + (children[item.handle] ?? []).filter { !$0.status.isTerminal }.map(\.handle)
        }
        let onCycle = cycleNodes(in: items, effectiveBlockers: needs)
        var waitsOutsideSubtree: Set<String> = []
        var neededBy: [String: Set<String>] = [:]
        func needed(by handle: String) -> Set<String> {
            if let known = neededBy[handle] { return known }
            var reached: Set<String> = []
            var frontier = (effectiveBlockers[handle] ?? []).filter { !$0.hasPrefix("exp:") }
            while let next = frontier.popLast() {
                guard reached.insert(next).inserted else { continue }
                frontier += needs[next] ?? []
            }
            neededBy[handle] = reached
            return reached
        }

        func ancestorObstructs(_ handle: String) -> Bool {
            var seen: Set<String> = [handle]
            var current = byHandle[handle]?.parent
            var depth = 0
            while let cur = current, depth < deskMaxGraphDepth, seen.insert(cur).inserted {
                depth += 1
                guard let ancestor = byHandle[cur] else { return false }
                if ancestor.status == .blocked || ancestor.requiresOwnerInput || ancestor.blockedReason?.trimmingCharacters(
                    in: .whitespacesAndNewlines).isEmpty == false { return true }
                if deferred[cur] == true { return true }
                if waitsOutsideSubtree.contains(cur) { return true }
                if let blockers = effectiveBlockers[cur], !blockers.isEmpty, seen.isDisjoint(with: needed(by: cur)) { return true }
                if onCycle.contains(cur) { return true }
                current = ancestor.parent
            }
            return false
        }

        var plans: [String: ItemPlan] = [:]
        plans.reserveCapacity(items.count)
        for item in items {
            let blockers = effectiveBlockers[item.handle] ?? []
            let isDef = deferred[item.handle] ?? false
            let cyc = onCycle.contains(item.handle)
            let descendants = DeskStore.descendants(of: item.handle, in: children, maxDepth: deskMaxGraphDepth)
            if !blockers.isEmpty {
                let internalHandles = Set(descendants.map(\.handle))
                if blockers.contains(where: { !internalHandles.contains($0) }) { waitsOutsideSubtree.insert(item.handle) }
            }
            let ready = !item.status.isTerminal && item.status != .blocked
                && !item.requiresOwnerInput
                && item.blockedReason?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false
                && blockers.isEmpty
                && !isDef
                && !cyc
            plans[item.handle] = ItemPlan(
                handle: item.handle,
                effectiveBlockers: blockers,
                isDeferred: isDef,
                isReady: ready,
                blockedByCycle: cyc,
                doneCount: descendants.filter { $0.status.isTerminal }.count,
                totalCount: descendants.count
            )
        }

        for item in items where plans[item.handle]?.isReady == true && ancestorObstructs(item.handle) {
            plans[item.handle]?.isReady = false
        }
        return Plan(byHandle: plans, nextUp: nextUp(in: items, plans: plans), children: children)
    }

    private static func nextUp(in items: [DeskItem], plans: [String: ItemPlan]) -> [String] {
        let ready = items.filter { plans[$0.handle]?.isReady == true }
        let ordered = ready.sorted { a, b in
            let ra = statusRank(a.status), rb = statusRank(b.status)
            if ra != rb { return ra < rb }
            if a.openedAt != b.openedAt { return a.openedAt < b.openedAt }
            let sa = DeskStore.aliasSeq(a.alias), sb = DeskStore.aliasSeq(b.alias)
            if sa != sb { return sa < sb }
            return a.handle < b.handle
        }
        return ordered.prefix(nextUpCap).map(\.handle)
    }


    static func cycleNodes(in items: [DeskItem], effectiveBlockers: [String: [String]]) -> Set<String> {
        var visited: Set<String> = []
        var onStack: Set<String> = []
        var stackOrder: [String] = []
        var cyclic: Set<String> = []

        func visit(_ node: String, depth: Int) {
            guard depth <= deskMaxGraphDepth else { return }
            if onStack.contains(node) {
                if let idx = stackOrder.lastIndex(of: node) {
                    for n in stackOrder[idx...] { cyclic.insert(n) }
                }
                return
            }
            if visited.contains(node) {
                return
            }
            visited.insert(node)
            onStack.insert(node)
            stackOrder.append(node)
            for next in effectiveBlockers[node] ?? [] where !next.hasPrefix("exp:") {
                visit(next, depth: depth + 1)
            }
            onStack.remove(node)
            stackOrder.removeLast()
        }

        for item in items { visit(item.handle, depth: 0) }
        return cyclic
    }

}
