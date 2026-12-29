import DeskCore
import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `WhatIsOut.swift` | `WhatIsOut`: what the agent said it would do or handed to someone and that is still open: each with the words and turn it was said in, how it stands and when it is next due, and the one piece of work in hand, read from the Desk, its jobs and the messages still waiting for an answer |

public struct WhatIsOut: Sendable {
    public struct Item: Equatable, Sendable, Identifiable {
        public let id: String
        public var link: String
        public var title: String
        public var stands: String
        public var quote: String?
        public var session: String?
        public var turn: String?
        public var due: Date?
        public var waits = false
        public var under: String?
    }

    public var items: [Item] = []
    public var inHand: Item?
    public var titles: [String: String] = [:]
    var state = FaceReadState.waiting(on: "Desk")

    var notice: String? {
        switch state {
        case .waiting: "I’m checking what’s still out…"
        case .unavailable(let failure): failure.message
        case .ready: nil
        }
    }

    public var next: Date? { items.compactMap(\.due).min() }
    public var counted: [Item] {
        let ids = Set(items.map(\.id))
        return items.filter { $0.under.map(ids.contains) != true }
    }

    public init() {}

    static func read(_ board: DeskBoardRead, plan: DeskSequencing.Plan, dataRoot: URL, at now: Date) -> WhatIsOut {
        var out = WhatIsOut()
        if board.deskState == nil || board.agentJobs.unavailableReason != nil {
            out.state = .unavailable(WireFailure(code: "open_work_unavailable", message: "I can’t read all the work on my Desk.",
                cause: board.deskError ?? board.agentJobs.unavailableReason, effects: .none))
        } else { out.state = .ready }
        out.titles = Dictionary(board.items.map { ($0.handle, line($0.plainTitle)) }, uniquingKeysWith: { first, _ in first })
        let onUser = board.onUser
        for item in board.items where !item.status.isTerminal {
            guard let step = item.step, step.source != nil || step.owedToPerson else { continue }
            let move = DeskNextMove(item, in: board.deskState, plan: plan.byHandle[item.handle], dataRoot: dataRoot, at: now)
            let due = Self.due(item, move: move, after: now), waits = move == .owner || onUser.contains(item.handle)
            let heard = step.heardIn
            out.items.append(Item(id: item.handle, link: "page:desk/" + item.handle, title: line(item.plainTitle),
                                  stands: waits ? "Waiting on you" : stands(item, move: move, due: due, at: now, dataRoot: dataRoot),
                                  quote: step.source, session: heard?.session, turn: heard?.turn, due: due, waits: waits))
        }
        for job in board.agentJobs.items where !job.state.isTerminal && !job.isOwn {
            let waits = WorkOverviewRead.needsUser(job)
            let id = WorkOverviewRead.executionID(job)
            out.items.append(Item(id: id, link: "page:desk/" + id, title: "A job with " + job.name,
                                  stands: waits ? "Waiting on you" : job.label,
                                  quote: job.name, session: job.commission.session, turn: job.commission.turn, waits: waits, under: job.desk.flatMap { board.movement.handles[$0] }))
        }
        if let desk = board.deskState, let piece = WorkInHand.read(desk, plan: plan, dataRoot: dataRoot, at: now) {
            out.inHand = Item(id: piece.handle, link: "page:desk/" + piece.handle, title: line(piece.title), stands: line(piece.line))
        }
        return out
    }

    @MainActor func with(_ owner: ContactThreadReadouts) -> WhatIsOut {
        var out = self
        let unread = owner.loaded ? owner.ledgerIssue ?? owner.unread.values.first : nil
        if let issue = owner.contactRefreshError ?? unread {
            out.state = .unavailable(WireFailure(code: "open_messages_unavailable", message: "I can’t tell which messages still need an answer.",
                cause: issue, effects: .none))
        } else if !owner.loaded, state == .ready { out.state = .waiting(on: "contacts") }
        guard owner.loaded, owner.contactRefreshError == nil else { return out }
        let lines = owner.lines
        for contact in owner.contacts {
            for line in lines[contact.id] ?? [] where line.fromAgent && !line.byPerson && line.turn != nil {
                guard let send = line.sendID, let standing = line.standing,
                      standing.awaited || standing.departure == .approval || standing.departure == .held else { continue }
                out.items.append(Item(id: "message:" + send, link: "page:home/agent/" + contact.id, title: "A message to " + contact.name,
                                      stands: standing.departure == .approval ? "Waiting for you to approve it" : standing.word,
                                      quote: contact.name, session: line.session, turn: line.turn, waits: standing.departure == .approval))
            }
        }
        return out
    }

    private static func due(_ item: DeskItem, move: DeskNextMove, after now: Date) -> Date? {
        let date: Date? = switch move {
        case .event(.moment(.at(let date))): date
        case .event(.moment(.every)): MyQueueReady.next(item, after: now, zone: .current)?.next
        case .event(.cause(.at(let date))): date
        default: nil
        }
        return date.flatMap { $0 > now ? $0 : nil }
    }

    private static func stands(_ item: DeskItem, move: DeskNextMove, due: Date?, at now: Date, dataRoot: URL) -> String {
        if let summary = item.step?.timeSummary, due != nil || item.step?.following?.lost != nil { return summary }
        if let due { return "I'm back to it " + when(due, at: now) }
        switch move {
        case .owner: return "Waiting on you"
        case .other(let name, _): return DeskWaitReading.Handoff(name, dataRoot: dataRoot).issue ?? "Waiting on " + line(name)
        case .agent, .event(.lastStep): return "I'm on it next"
        case .event(.change): return "I’m waiting for a change"
        case .event(.liveStep): return "A step of it is still open"
        case .event(.conditions): return item.blockedReason.trimmedNonEmpty.map { "Held: " + line($0) } ?? "Held until something else is done"
        case .event(.stopped): return "Stopped"
        case .event(.unavailable): return "I can't tell when I'm back to it"
        case .event(.cause(.at)), .event(.moment(.at)): return "Its time has come"
        case .event(.cause(let trigger)) where trigger.userWords != nil: return "Waiting for " + line(trigger.userWords ?? trigger.words)
        case .event(.cause): return "I go on when what it waits for comes"
        case .event(.moment(.userWrites)): return "I go on when you write"
        case .event(.moment(.userHere)): return "I go on when you're back"
        case .event(.moment(.userAway)): return "I go on when you step away"
        case .event(.moment(.news(let words))): return "I'm waiting for " + MyQueue.news(line(words))
        case .event(.moment(.afterCard)): return "I go on once its card is answered"
        case .event(.moment(.signal)): return "I go on when what it waits for comes"
        case .event(.moment): return "I'm back to it in my own time"
        case .event: return "No time is set for it"
        case .closed: return "Done"
        }
    }

    static func when(_ date: Date, at now: Date) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        if Calendar.current.isDate(date, inSameDayAs: now) { return "at " + time }
        if date.timeIntervalSince(now) < 6 * 86_400 { return "on " + date.formatted(.dateTime.weekday(.wide)) + " at " + time }
        return "on " + date.formatted(.dateTime.month(.abbreviated).day()) + " at " + time
    }

    private static func line(_ text: String) -> String {
        TextClipping.ellipsized(WorkOverviewRead.safe(text).split(whereSeparator: \.isWhitespace).joined(separator: " "), 121)
    }
}
