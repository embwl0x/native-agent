import DeskCore
import Foundation
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `Counted.swift` | `Counted`: one open thing someone is counting on, read from its owner (a plan of the user's, a step that waits for news, a question or a stance of the agent's own): its words, what would end it, who has the move, by when and since when |

package struct Counted: Sendable {
    package enum Owner: Sendable {
        case plan(MemoryPlan)
        case step(MyQueue.Entry, topic: String)
        case question(care: UUID, id: UUID)
        case stance(care: UUID, view: CognitiveCare.Stance)
    }

    package let owner: Owner
    package let key: String
    package let words: String
    package let ends: String
    package let move: String?
    package let by: Date?
    package let since: Date?

    package init(_ plan: MemoryPlan) {
        self.init(owner: .plan(plan), words: plan.statement, ends: plan.ends, move: plan.move, by: plan.due?.at, since: plan.saidAt)
    }

    package init(_ entry: MyQueue.Entry, topic: String, since: Date) {
        self.init(owner: .step(entry, topic: topic), words: entry.item.title, ends: topic, since: since)
    }

    init(owner: Owner, words: String, ends: String, move: String? = nil, by: Date? = nil, since: Date? = nil) {
        (self.owner, self.words, self.ends, self.move, self.by, self.since) = (owner, words, ends, move, by, since)
        key = switch owner {
        case .plan(let plan): "plan:" + plan.id
        case .step(let entry, _): "step:" + entry.item.handle
        case .question(_, let id): "question:" + id.uuidString
        case .stance(let care, let view):
            "stance:" + care.uuidString + ":" + StableHash.sha256UUID(utf8: [view.text, view.because, view.wouldChangeMind]
                .map { "\($0.utf8.count):\($0)" }.joined()).uuidString
        }
    }

    package func waits(on sender: String) -> Bool {
        func parts(_ name: String) -> Set<String> {
            Set(name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).split { !$0.isLetter && !$0.isNumber }.map(String.init))
        }
        let from = parts(String(sender.prefix { $0 != "<" }))
        if case .step(_, let topic) = owner { return !from.isEmpty && from.isSubset(of: parts(topic)) }
        guard let move, move.lowercased() != "user" else { return false }
        let named = parts(move)
        return !named.isEmpty && !from.isEmpty && (named.isSubset(of: from) || from.isSubset(of: named))
    }
}
