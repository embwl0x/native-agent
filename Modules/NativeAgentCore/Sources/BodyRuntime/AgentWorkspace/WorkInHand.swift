import DeskCore
import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `WorkInHand.swift` | The one piece of work the agent is in the middle of and where it stands, read from the Desk and never written |

package struct WorkInHand: Sendable, Equatable {
    package enum Standing: Sendable, Equatable {
        case going
        case resting(String)
        case waiting(String)

        var canTakeHour: Bool {
            if case .waiting = self { return false }
            return true
        }
    }

    package let handle: String
    package let alias: String
    package let title: String
    package let standing: Standing

    package var session: String { WorkConversation.id(handle) }
    package var line: String { "In the middle of " + title }
    package var words: String {
        switch standing {
        case .going: "Going"
        case .resting(let words): words
        case .waiting(let words): words
        }
    }

    static func forHour(_ state: DeskState, dataRoot: URL) async throws -> WorkInHand? {
        let level = OwnWork.current
        guard level != .off else { return nil }
        var released = Set<String>()
        if level != .whenever {
            let owed = try await Attention.owed(dataRoot: dataRoot)
            for item in state.items where item.isOwnWork && !item.status.isTerminal {
                if owed.contains(where: { row in
                    guard let event = row.happening, event.route == item.workSession, event.ownWork != false, !MindStream.isHour([row]) else { return false }
                    if let filed = item.step?.filedAt.flatMap(DeskClock.parseISO), let born = DeskClock.parseISO(row.at), filed > born { return false }
                    if let once = MyQueueReady.heldOccurrence(event) {
                        guard let occurrence = MyQueueCarried.occurrenceDate(once) else { return false }
                        return MyQueueReady.carriesDirectly(item) && MyQueueReady.once(item, occurrence) == once
                    }
                    if item.step?.causalWait != nil { return MyQueue.causalStep(item, in: state.items, for: event, at: Date()) != nil }
                    return event.kind == .returned || event.kind == .moment
                }) { released.insert(item.handle) }
            }
        }
        return read(state, dataRoot: dataRoot, released: released, forHour: true)
    }

    package static func read(_ state: DeskState, plan: DeskSequencing.Plan? = nil, dataRoot: URL, at now: Date = Date(), released: Set<String> = [], forHour: Bool = false) -> WorkInHand? {
        let candidates = state.items.filter { item in
            guard !forHour || item.isOwnWork else { return false }
            return isPiece(item, at: now, released: released.contains(item.handle))
        }
        guard !candidates.isEmpty else { return nil }
        let begun = WorkConversation.opened(candidates.map(\.handle), dataRoot: dataRoot)
        let plan = plan ?? DeskSequencing.compute(state, now: now)
        let live = Set(ChatTurnSteering.liveSessions(dataRoot: dataRoot))
        let pieces = candidates.compactMap { item -> (piece: WorkInHand, moved: Date)? in
            guard begun[item.handle] != nil || item.isOwnWork, let moved = DeskClock.parseISO(item.updatedAt),
                  let standing = standing(item, in: state, plan: plan, live: live, dataRoot: dataRoot, at: now, released: released.contains(item.handle)) else { return nil }
            return (WorkInHand(handle: item.handle, alias: item.alias, title: item.plainTitle, standing: standing), moved)
        }
        let going = pieces.filter { $0.piece.standing == .going }, resting = pieces.filter { $0.piece.standing.canTakeHour }
        return (going.isEmpty ? resting.isEmpty ? pieces : resting : going).max { ($0.moved, $1.piece.handle) < ($1.moved, $0.piece.handle) }?.piece
    }

    static func going(_ state: DeskState, dataRoot: URL, at now: Date) async -> [DeskItem] {
        let aimed = state.items.filter { isRoundCandidate($0, at: now) }
        guard !aimed.isEmpty else { return [] }
        let plan = DeskSequencing.compute(state, now: now), live = Set(ChatTurnSteering.liveSessions(dataRoot: dataRoot))
        var going: [DeskItem] = []
        for item in aimed {
            if await isGoing(item, in: state, plan: plan, live: live, dataRoot: dataRoot, at: now) { going.append(item) }
        }
        return going
    }

    static func isRoundCandidate(_ item: DeskItem, at now: Date) -> Bool { item.takesRounds && isPiece(item, at: now) }

    static func isGoing(_ item: DeskItem, in state: DeskState, plan: DeskSequencing.Plan, live: Set<String>, dataRoot: URL, at now: Date) async -> Bool {
        if standing(item, in: state, plan: plan, live: live, dataRoot: dataRoot, at: now) == .going { return true }
        guard item.round?.outcome == .behind, !item.waitsOnParty else { return false }
        return await WorkRound.runs(item.workSession, dataRoot: dataRoot)
    }

    private static func isPiece(_ item: DeskItem, at now: Date, released: Bool = false) -> Bool {
        guard MyQueue.carries(item) else { return false }
        guard let step = item.step else { return true }
        return step.canRun && (released || step.action == nil && step.say == nil && step.rhythm == nil)
            && MyQueue.entry(item).map { MyQueue.isOver($0, at: now) } != true
    }

    package static func standing(_ item: DeskItem, in state: DeskState, plan: DeskSequencing.Plan, live: Set<String>, dataRoot: URL,
                                 at now: Date, released: Bool = false) -> Standing? {
        if !item.status.isTerminal, live.contains(WorkConversation.id(item.handle)) { return .going }
        let move = DeskNextMove(item, in: state, plan: plan.byHandle[item.handle], dataRoot: dataRoot, at: now)
        switch move {
        case .event(.lastStep): return OwnWork.rest(item).map(Standing.resting) ?? .going
        case .event(.change) where released, .event(.cause) where released, .event(.review) where released, .event(.moment) where released:
            return .resting(OwnWork.rest(item) ?? "Waiting for an hour of my own")
        case .agent: return ownStanding(item, dataRoot: dataRoot, at: now, released: released)
        case .event(.moment(.at(let date))) where date <= now: return ownStanding(item, dataRoot: dataRoot, at: now, released: released)
        case .event(.stopped) where item.isStopped: return .waiting("Stopped by you")
        case .closed, .event(.stopped), .event(.unavailable): return nil
        case .owner: return .waiting("Waiting on you")
        case .other(let name, _): return .waiting(DeskWaitReading.Handoff(name, dataRoot: dataRoot).issue ?? "Waiting on " + name)
        case .event: return move.comesBack(MyQueue.entry(item), at: now, handoff: DeskWaitReading.handoff(dataRoot)).map { .waiting("Waiting: " + $0) }
        }
    }

    private static func ownStanding(_ item: DeskItem, dataRoot: URL, at now: Date, released: Bool) -> Standing {
        if let rest = OwnWork.rest(item), item.round?.outcome != .behind || released { return .resting(rest) }
        if item.goesOn {
            guard item.isOwnWork, PersonPresence.read(dataRoot: dataRoot, now: now).transition?.here == true else { return .going }
            return .waiting("Goes on when you're away")
        }
        if let handled = item.handledThrough, handled < item.updatedAt { return .going }
        guard item.handledThrough != nil else { return .going }
        switch item.round?.outcome {
        case .behind: return .waiting("Waiting on " + (item.round?.behind ?? "work I gave out"))
        case .made, .looked, .nothing, .stopped, .resumed, nil: return .resting("Waiting for an hour of my own")
        }
    }
}
