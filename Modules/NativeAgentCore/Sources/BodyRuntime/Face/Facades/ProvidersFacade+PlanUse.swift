import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import ProviderRouting
// Blueprint: | `ProvidersFacade+PlanUse.swift` | Read the accounts on opening Providers or the one named in a usage question, without opening a model session |

extension ProvidersFacade {
    nonisolated static func readPlans(at root: URL) async {
        await withTaskGroup(of: Void.self) { group in
            for id in PlanUse.readable {
                group.addTask { _ = try? await PlanUse.ask(id, root: root, codex: CodexSessions.rateLimits) }
            }
        }
    }

    nonisolated static func usageQuestion(_ query: String, named: Set<String>) -> (provider: String, only: Bool)? {
        let tokens = AppActions.words(query)
        let words = Set(tokens)
        let measures: Set<String> = ["balance", "credits", "credit", "resets", "reset", "quota", "allowance",
                                     "usage", "limits", "limit", "overage", "expire", "expires", "expiry", "renewal", "renews", "refill"]
        let measured = !words.isDisjoint(with: measures)
        func amount(_ phrase: Set<String>) -> Bool {
            phrase.isSuperset(of: ["how", "much"]) || phrase.isSuperset(of: ["when", "back"])
                || phrase.contains("remaining") || phrase.isSuperset(of: ["what", "left"])
        }
        guard measured || amount(words) || tokens.last == "left" else { return nil }
        let ids = named.intersection(PlanUse.providers).filter { $0.contains("_") }
        let asked = words.subtracting(ids.flatMap { AppActions.words($0) })
        var matches = Set(ids.map(ProviderInfo.accountRoute))
        var subject = asked.subtracting(measures)
        for id in PlanUse.providers {
            let name = ProviderInfo.shownName(id, runtime: id)
            let names = Set(AppActions.words(name)).subtracting(["api", "account", "cli", "via", "code"])
            if !names.isDisjoint(with: asked) || asked.contains(id) {
                matches.insert(ProviderInfo.accountRoute(id))
                subject.subtract(names)
            }
        }
        guard matches.count == 1, let provider = matches.first else { return nil }
        let other = subject.subtracting(["account", "api", "plan", "how", "much", "what", "s", "is", "left", "remaining",
                                         "when", "does", "come", "back", "do", "i", "have", "my", "on", "in", "for", "of", "the"])
        if other.isEmpty || measured { return (provider, other.isEmpty) }
        let names = words.subtracting(subject)
        for phrase in tokens.split(separator: "and") where other.isDisjoint(with: phrase) && !names.isDisjoint(with: phrase) {
            if amount(Set(phrase)) || phrase.last == "left" { return (provider, false) }
        }
        return nil
    }

    nonisolated static func usageAnswer(_ provider: String, turn: Turn, root: URL) async throws -> String {
        let name = ProviderInfo.shownName(provider, runtime: provider)
        let hidden = "I can only check account usage in a direct conversation with you."
        guard turn.canReadAccountBalance else { return hidden }
        let plan = try await PlanUse.ask(provider, root: root, codex: CodexSessions.rateLimits)
        guard turn.canReadAccountBalance else { return hidden }
        guard let plan else { return "I can’t read usage for \(name) with the current connection." }
        return plan.name + "\n" + plan.accountWords(at: Date())
    }
}
