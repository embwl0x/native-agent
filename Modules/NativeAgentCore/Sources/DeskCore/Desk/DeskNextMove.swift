import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `DeskNextMove.swift` | Resolve a Desk item's next party or event for attention, pickup and readback; a wait saved only in words, which no row can answer, is read as the agent's to take up, with those words kept as a note |

package enum DeskNextMove: Equatable, Sendable {
    case agent
    case owner
    case other(String, confirmed: Bool = true)
    case event(Event)
    case closed

    package enum Event: Equatable, Sendable {
        case moment(MyQueue.When)
        case cause(DeskStep.CausalWait.Trigger)
        case liveStep
        case lastStep(String)
        case review
        case change
        case conditions
        case stopped
        case unavailable
    }

    package init(_ item: DeskItem, in state: DeskState? = nil, plan: DeskSequencing.ItemPlan? = nil, dataRoot: URL? = nil, at now: Date = Date()) {
        if item.status.isTerminal { self = .closed; return }
        if item.isStopped { self = .event(.stopped); return }
        if let party = Self.party(item, dataRoot: dataRoot) { self = party; return }
        let step = item.step
        if step?.canRun == false {
            self = step?.status == .stopped ? .event(.stopped) : .event(.unavailable)
        } else if item.status == .blocked, item.blockedOn.isEmpty, step?.causalWait == nil, step?.action == nil,
                  step?.say == nil, !DeskSequencing.isDeferred(item, now: now) {
            self = .event(.review)
        } else if step?.causalWait == nil, let state, MyQueue.waitsOnSteps(item, in: state.items) {
            self = .event(.liveStep)
        } else if item.status == .blocked || item.blockedReason.trimmedNonEmpty != nil || plan?.isReady == false {
            self = .event(.conditions)
        } else if let cause = step?.causalWait {
            self = .event(.cause(cause.trigger))
        } else if let state, let dataRoot, let decision = MyQueue.PursuitReturn(item, in: state.items),
                  (try? decision.pending(dataRoot: dataRoot)) == true {
            self = .event(.lastStep(decision.lane.alias))
        } else if item.waitsForChange {
            self = .event(.change)
        } else if let step, !item.goesOn || step.following?.released == false {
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
        case .event: "event"
        case .closed: "closed"
        }
    }

    package func comesBack(_ entry: MyQueue.Entry? = nil, next: Date? = nil, at now: Date = Date(), handoff: (String) -> String) -> String? {
        if let source = entry?.step.following, let date = entry?.step.followedTime {
            switch self {
            case .event(.moment(.at)), .event(.cause(.at)): return MyQueue.shown(date) + " · " + source.reason()
            default: break
            }
        }
        return switch self {
        case .agent: "now"
        case .owner: "review on the user's next message and stay held until handed back"
        case .other(let name, _): handoff(name)
        case .event(.cause(let trigger)): trigger.words
        case .event(.liveStep): "when the last live step ends"
        case .event(.lastStep(let alias)): "now: desk." + alias + " ended"
        case .event(.review): "when it changes"
        case .event(.change): "when the work or what I read changes"
        case .event(.conditions): "when the block clears"
        case .event(.moment(let moment)):
            switch moment {
            case .ownTurn: "now"
            case .userWrites, .userHere, .userAway: moment.row?.words
            case .news(let words): (entry.map { MyQueue.releaseNotes(for: $0).isEmpty } == false ? "released by " : "") + MyQueue.news(words)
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
        case .agent: "now"
        case .owner: "waiting on owner"
        case .other(let name, _): "waiting on " + name
        case .event(.moment(.news(let words))): MyQueue.news(words)
        case .event(.moment(let moment)): moment.stored + (moment.card.map { " " + $0 } ?? "")
        case .event(.cause(let trigger)): trigger.words
        case .event(.liveStep): "last step ending"
        case .event(.lastStep(let alias)): "desk." + alias + " ended"
        case .event(.review): "review when changed"
        case .event(.change): "waiting for a change"
        case .event(.conditions): "blocked"
        case .event(.stopped): "stopped"
        case .event(.unavailable): "unavailable"
        case .closed: "closed"
        }
    }
}

extension DeskItem {
    mutating func takeUpWordWait(dataRoot: URL) {
        guard let words = waitingOn.trimmedNonEmpty, assignee.trimmedNonEmpty.map({ $0 == "agent" }) != false,
              OwnerAttentionPolicy.matchesOwner(words, dataRoot: dataRoot) == false else { return }
        let told = [words, blockedReason.trimmedNonEmpty].compactMap { $0 }.joined(separator: " · ")
        notes.append(DeskNote(ts: updatedAt, text: "This waited on: " + told, author: "system"))
        waitingOn = nil
        blockedReason = nil
        if status == .blocked { status = .next }
    }
}

extension DeskState {
    func move(for item: DeskItem, dataRoot: URL) -> DeskNextMove {
        let plan = DeskSequencing.compute(self).byHandle[item.handle]
        return DeskNextMove(item, in: self, plan: plan, dataRoot: dataRoot)
    }
}
