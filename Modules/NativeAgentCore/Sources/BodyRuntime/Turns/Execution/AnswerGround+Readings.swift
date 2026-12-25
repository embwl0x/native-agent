import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import ProviderRouting
import Synchronization
// Blueprint: | `AnswerGround+Readings.swift` | The owner's account question and its follow-up use the dated fields of the current sign-in, with the same find call as the door |

extension AnswerGround {
    static let readingKey = "accountReading"

    final class Reading: Sendable {
        let words: String
        private let reference: JSONValue?
        private let shown = Mutex(false)

        init(words: String, reference: JSONValue? = nil) {
            self.words = words
            self.reference = reference
        }

        func delivered(in input: String) {
            if reference != nil, input.contains(words) { shown.withLock { $0 = true } }
        }

        var delivered: JSONValue? { shown.withLock { $0 } ? reference : nil }
    }

    static func reading(for context: TurnContext, after rows: [HistoryChatMessage], turn: Turn) -> Reading? {
        guard turn.canReadAccountBalance else { return nil }
        let query = turn.queryUserMessage ?? context.userMessage
        let named = ProvidersFacade.usageQuestion(query, named: AppActions.named(query))?.provider
        let previous = rows.last { row in
            row.role == "assistant" && !row.isCard && row.facts["mechanicalKind"] == nil
                && (row.session ?? turn.session) == turn.session
        }
        let prior = previous?.facts["untrusted_sources"]?.arrayValue?.isEmpty == false ? nil : previous?.facts[readingKey]?.objectValue
        let earlier = prior?["provider"]?.nonblankString
        func usual() -> Reading? {
            PlanUse.forTurn(at: turn.dataRoot, thinkingOn: context.providerId).map { Reading(words: $0) }
        }
        guard let provider = named ?? earlier, PlanUse.providers.contains(provider) else { return usual() }
        let call = "find:\"\(provider) usage\""
        guard let plan = PlanUse.standing(at: turn.dataRoot).first(where: { $0.provider == provider }) else {
            return Reading(words: "No held reading for \(call)")
        }
        let now = Date()
        let reference: JSONValue
        do { reference = try plan.observation(at: now) }
        catch { return Reading(words: "I couldn’t compare \(call)") }
        if named == nil, prior?["binding"] != reference.objectValue?["binding"] {
            return Reading(words: "Earlier sign-in unavailable · \(call) checks the current one")
        }
        let difference = earlier == provider ? change(prior, reference.objectValue) : nil
        if named == nil, difference == nil { return usual() }
        let title = "Held · " + plan.name + " · " + call + (difference.map { " · " + $0 } ?? "")
        return Reading(words: EvidenceFrame.framed(title, plan.accountWords(at: now)).trimmingCharacters(in: .newlines),
                       reference: named == nil ? nil : reference)
    }

    private static func change(_ old: [String: JSONValue]?, _ new: [String: JSONValue]?) -> String? {
        guard let old, let new, old["binding"] == new["binding"] else { return "different sign-in" }
        guard let before = old["fields"]?.objectValue, let now = new["fields"]?.objectValue else { return "comparison unavailable" }
        if before.keys.contains(where: { now[$0] == nil }) { return "some earlier readings unavailable" }
        var changed = false
        for (key, field) in before {
            guard let prior = field.arrayValue, let next = now[key]?.arrayValue,
                  let a = prior.first?.doubleValue, let b = next.first?.doubleValue else { return "comparison unavailable" }
            if b < a { return "only older evidence for some fields" }
            if prior.last != next.last { changed = true }
        }
        if changed { return "reading differs" }
        return now.count > before.count ? "new fields" : nil
    }
}
