import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `QueueEntry.swift` | One step on the agent's own list as every queue action and Desk read answers it: its words, whose move it is, what it waits on and what brings it back |

public struct QueueEntry: DoorThing {
    public static let kind = "queue_item"

    public let id: String
    public package(set) var words: String
    public let nextMove: String
    public let when: String
    public let waitsOn: [String]
    public let comesBack: String?
    public let ends: String?
    public let watch: [String]?
    public package(set) var filedAt: String?
    public package(set) var updatedAt: String?
    public package(set) var waitFor: JSONValue?
    public let aim: DeskAim?
    public let best: JSONValue?

    package init(_ entry: MyQueue.Entry, in state: DeskState, plan: DeskSequencing.ItemPlan?, move: DeskNextMove, next: Date? = nil,
                at now: Date = Date(), dataRoot: URL? = nil, resting: String? = nil, handoff: (String) -> String) {
        var waits: [String] = []
        if let plan {
            waits = plan.effectiveBlockers.map { handle in
                state.items.first(where: { $0.handle == handle }).map { "desk." + $0.alias } ?? handle
            }
            if plan.isDeferred, let deferUntil = entry.item.deferUntil { waits.append("deferred until " + deferUntil) }
            if plan.blockedByCycle { waits.append("dependency cycle; repair the named dependencies") }
            if let parent = plan.heldBy {
                waits.append("held by " + (state.items.first(where: { $0.handle == parent }).map { "desk." + $0.alias } ?? parent)
                    + " above it until that can move")
            }
        } else {
            waits.append("Desk dependency readiness unavailable")
        }
        if let trigger = entry.step.causalWait?.trigger, trigger.userWords != nil,
           resting != nil || move != .event(.cause(trigger)) {
            waits.insert(trigger.words, at: 0)
        }
        waits += entry.itemWaits(dataRoot: dataRoot).filter { $0 != move.condition }
        if entry.step.status == .stopped { waits.append("stopped; reconcile before acting") }
        if entry.step.statusIsUnreadable { waits.append("saved step status unreadable; repair before acting") }
        if let issue = SchedulerJobNormalizer.cronIssue(entry.step.rhythm) { waits.append(issue.localizedDescription) }
        else if move == .event(.unavailable) { waits.append("condition unavailable; repair " + entry.step.when) }
        id = entry.name
        words = entry.step.words
        watch = entry.step.watch
        nextMove = resting == nil ? move.who : "event"
        when = TextClipping.ellipsized(resting ?? move.condition, 200)
        waitsOn = waits.prefix(5).map { TextClipping.ellipsized($0, 200) } + (waits.count > 5 ? ["+\(waits.count - 5) more; desk.read {handle} lists them"] : [])
        comesBack = resting == nil ? move.comesBack(entry, next: next, at: now, handoff: handoff).map { TextClipping.ellipsized($0, 200) } : nil
        ends = if case .time(let ends) = MyQueue.until(entry) { MyQueue.shown(ends) } else { nil }
        filedAt = entry.step.filedAt ?? entry.item.openedAt
        if case .event(.cause(let trigger)) = move { waitFor = trigger.json }
        else { waitFor = move.when?.row.map { DeskStep.CausalWait.Trigger.row($0).json } }
        aim = entry.item.aim
        best = switch entry.step.best {
        case .words(let words)?: .string(TextClipping.ellipsized(words, 200))
        case let made?: made.json
        case nil: nil
        }
    }
}
