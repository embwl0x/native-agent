import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `DeskNextMove.swift` | Resolve a Desk item's next party or event for attention, pickup and readback |

package enum DeskNextMove: Equatable, Sendable {
    case agent
    case owner
    case other(String, confirmed: Bool = true)
    case event(Event)
    case closed

    package enum Event: Equatable, Sendable {
        case moment(MyQueue.When)
        case cause(DeskStep.CausalWait.Trigger)
        case pursuit
        case liveStep
        case lastStep(String)
        case review
        case conditions
        case stopped
        case unavailable
    }

    package init(_ item: DeskItem, in state: DeskState? = nil, plan: DeskSequencing.ItemPlan? = nil, dataRoot: URL? = nil, at now: Date = Date()) {
        if item.status.isTerminal { self = .closed; return }
        if let party = Self.party(item, dataRoot: dataRoot) { self = party; return }
        let step = item.step
        if step?.canRun == false {
            self = step?.status == .stopped ? .event(.stopped) : .event(.unavailable)
        } else if !item.isPursuit, item.status == .blocked, item.blockedOn.isEmpty, step?.causalWait == nil, step?.action == nil,
                  step?.say == nil, !DeskSequencing.isDeferred(item, now: now) {
            self = .event(.review)
        } else if item.isPursuit, step?.causalWait == nil {
            if let state, state.items.contains(where: { $0.laneOf == item.handle && !$0.status.isTerminal }) {
                self = .event(.liveStep)
            } else if let state, let dataRoot, let decision = MyQueue.PursuitReturn(item, in: state.items) {
                do {
                    if try !decision.pending(dataRoot: dataRoot) { self = .event(.pursuit) }
                    else if plan?.isReady == false { self = .event(.conditions) }
                    else { self = .event(.lastStep(decision.lane.alias)) }
                } catch {
                    self = .event(.unavailable)
                }
            } else {
                self = .event(.pursuit)
            }
        } else if item.status == .blocked || item.blockedReason.trimmedNonEmpty != nil || plan?.isReady == false {
            self = .event(.conditions)
        } else if let cause = step?.causalWait {
            self = .event(.cause(cause.trigger))
        } else if let step {
            switch MyQueue.When(step.when, card: step.card) {
            case .ownTurn?: self = .agent
            case let when?: self = .event(.moment(when))
            case nil: self = .event(.unavailable)
            }
        } else {
            self = .agent
        }
    }

    package static func party(_ item: DeskItem, dataRoot: URL? = nil) -> Self? {
        guard !item.status.isTerminal else { return nil }
        if let name = item.waitingOn.trimmedNonEmpty {
            let match = OwnerAttentionPolicy.matchesOwner(name, dataRoot: dataRoot ?? PersistenceCore.defaultDataRoot())
            return match == true ? .owner : .other(name, confirmed: match != nil)
        }
        guard let assignee = item.assignee.trimmedNonEmpty, assignee != "agent" else { return nil }
        return assignee == "owner" ? .owner : .other(assignee)
    }

    package var when: MyQueue.When? {
        switch self {
        case .agent: .ownTurn
        case .event(.moment(let moment)): moment
        default: nil
        }
    }

    package var who: String {
        switch self {
        case .agent: "agent"
        case .owner: "owner"
        case .other: "other"
        case .event(.pursuit): "none"
        case .event: "event"
        case .closed: "closed"
        }
    }

    package func comesBack(_ entry: MyQueue.Entry? = nil, next: Date? = nil, at now: Date = Date()) -> String? {
        switch self {
        case .agent: "my free time"
        case .owner: "review on the user's next message and stay held until handed back"
        case .other(let name, _): "when handed back from " + name
        case .event(.cause(let trigger)): trigger.words
        case .event(.pursuit): "no automatic return"
        case .event(.liveStep): "when the last live step ends"
        case .event(.lastStep(let alias)): "desk." + alias + " ended. Review once on my next own turn"
        case .event(.review): "once per change in my free time"
        case .event(.conditions): "when the block clears"
        case .event(.moment(let moment)):
            switch moment {
            case .nextTurn: entry?.owedToPerson == true ? "the user's next turn in its conversation" : "my next turn"
            case .ownTurn, .quiet: "my free time"
            case .userWrites(let door): "the user's next message" + (door.map { " on " + $0.rawValue } ?? "")
            case .userHere: "the user arriving"
            case .userAway: "the user stepping away"
            case .news(let words): (entry.map { MyQueue.releaseNotes(for: $0).isEmpty } == false ? "released by news about " : "news about ") + words
            case .signal(let name): (entry.map { MyQueue.releaseNotes(for: $0).isEmpty } == false ? "released by the signal " : "the signal ") + name
            case .afterCard(let card): "card " + card + (entry.map { MyQueue.cardIsReleased($0, card: card) } == true ? " settled" : " settling")
            case .at(let date): date > now ? MyQueue.shown(date) : "its time came " + MyQueue.shown(date)
            case .every: next.map { MyQueue.shown($0) } ?? "the next time on its rhythm"
            }
        default: nil
        }
    }

    package var condition: String {
        switch self {
        case .agent: "own_turn"
        case .owner: "waiting on owner"
        case .other(let name, _): "waiting on " + name
        case .event(.moment(let moment)): moment.stored + (moment.card.map { " " + $0 } ?? "")
        case .event(.cause(let trigger)): trigger.words
        case .event(.pursuit): "no return scheduled"
        case .event(.liveStep): "last step ending"
        case .event(.lastStep(let alias)): "own_turn after desk." + alias + " ended"
        case .event(.review): "review when changed"
        case .event(.conditions): "blocked"
        case .event(.stopped): "stopped"
        case .event(.unavailable): "unavailable"
        case .closed: "closed"
        }
    }
}
