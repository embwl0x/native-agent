import Synchronization
import Dispatch
import Foundation
import MacNerves
import MindCore
import NativeAgentCore
import PersistenceCore
import DeskCore
import SenseCore
import ProviderRouting
import NativeAgentShared
// Blueprint: | `AppActions+Ranking.swift` | One action and page ranking. Contact names follow their own session capabilities. Automatic suggestions need direct support or a standout match |

extension AppActions {
    static func named(_ text: String) -> Set<String> {
        Set(text.lowercased().split(whereSeparator: { $0.isWhitespace || ",;!?()".contains($0) })
            .map { String($0.hasPrefix("+") ? $0.dropFirst() : $0[...]) })
    }

    static func words(_ text: String) -> [String] {
        text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    static func intentWords(_ text: String) -> [String] { Array(Set(words(text))).sorted() }

    private struct WordKey: Hashable {
        let text: String
        let normalized: Bool
    }
    private static let wordSets = Mutex<[WordKey: Set<String>]>([:])

    static func wordSet(_ text: String, normalized: Bool = false) -> Set<String> {
        let key = WordKey(text: text, normalized: normalized)
        return wordSets.withLock { wordSets in
            if let known = wordSets[key] { return known }
            let set = Set(normalized ? MemoryRecallScoring.lexicalTokens(text) : words(text))
            if wordSets.count >= 4096 { wordSets.removeAll(keepingCapacity: true) }
            wordSets[key] = set
            return set
        }
    }

    static func namedPages(_ query: String, actions: [AppAction], pages: [String: QuietToolPage])
        -> (pages: Set<String>, whole: Bool, spoken: Set<String>) {
        var names: [String: Set<String>] = [:]
        func add(_ name: String, page: String) {
            let key = words(name).joined(separator: " ")
            if !key.isEmpty { names[key, default: []].insert(page) }
        }
        let registeredPages = QuietToolPage.all + [QuietToolPage.inbox] + QuietToolPage.unindexed + Array(pages.values)
        let ownPages = Set(actions.map(\.page) + registeredPages.map(\.id)).subtracting(["*"])
        for page in ownPages { add(page, page: page) }
        for page in registeredPages { add(page.title, page: page.id) }
        for (alias, page) in AppDoorNames.aliases where ownPages.contains(page) { add(alias, page: page) }
        for action in actions where action.page != "*" {
            if let gate = action.schema?.macIntegration { add(gate.integration, page: action.page) }
        }
        func singular(_ word: String) -> String { word.count > 3 && word.hasSuffix("s") ? String(word.dropLast()) : word }
        let candidates = names.map { (words: words($0.key).map(singular), pages: $0.value) }.sorted { $0.words.count > $1.words.count }
        let said = words(query)
        let asked = said.map(singular)
        var result = Set<String>(), spoken = Set<String>(), offset = 0, whole = true
        while offset < asked.count {
            if let match = candidates.first(where: { asked.dropFirst(offset).starts(with: $0.words) }) {
                if offset > 0 || asked.count == match.words.count {
                    result.formUnion(match.pages)
                    spoken.formUnion(said[offset..<offset + match.words.count])
                } else { whole = false }
                offset += match.words.count
            } else {
                whole = false
                offset += 1
            }
        }
        return (result, whole && !result.isEmpty, spoken)
    }

    enum RankingPurpose { case find, advice, opening }

    static func ranked(_ query: String, pages: [String: QuietToolPage], dataRoot: URL, memory: MemoryStore,
                       inventory snapshot: Inventory? = nil, purpose: RankingPurpose = .find, turn: Turn?)
        async throws -> (actions: [AppAction], pages: [QuietToolPage], items: [String: AppAction], gaps: [String: String],
                         pageGaps: [String: String]) {
        let checked: Inventory
        if let snapshot { checked = snapshot } else { checked = try await inventory(dataRoot: dataRoot, turn: turn) }
        let actions = discoveryActions(checked.actions)
        let pageList = pages.values.sorted { $0.id < $1.id }
        let known = try actionNames(dataRoot: dataRoot)
        let texts = actionTexts(actions, pages: pages, known: known) + pageList.map(pageText)
        let tokens = named(query)
        var excluded = Set(actions.map(\.id).filter { tokens.contains("-" + $0.lowercased()) })
        let named = tokens
        let terms = query.split(whereSeparator: \.isWhitespace).filter {
            !excluded.contains(String($0.dropFirst())) || !$0.hasPrefix("-")
        }
        let positive = terms.joined(separator: " ")
        var asked = intentWords(positive)
        if purpose == .find, terms.first?.lowercased() == "find", asked.count > 1 {
            excluded.insert("find")
            asked.removeAll { $0 == "find" }
        }
        let (pagesNamed, onlyPages, pageWords) = namedPages(positive, actions: actions, pages: pages)
        var beyond = directMatchWords(asked.filter { !pageWords.contains($0) })
        if purpose == .find {
            asked = Array(Set(asked.map(RecallLexicalNormalization.term)).subtracting(RecallLexicalNormalization.stopWords))
            beyond = Array(Set(beyond.map(RecallLexicalNormalization.term)))
        }
        func matchWords(_ text: String) -> Set<String> { wordSet(text, normalized: purpose == .find) }
        let spoken = " " + words(positive).joined(separator: " ") + " "
        func mentioned(_ name: String) -> Bool {
            let phrase = words(name).joined(separator: " ")
            return !phrase.isEmpty && spoken.contains(" " + phrase + " ")
        }
        var identified = Set<String>()
        for (name, ids) in known where mentioned(name) { identified.formUnion(ids) }
        let hostCall = named.contains { $0.hasPrefix("host.") }
        func isExplicit(_ action: AppAction) -> Bool {
            named.contains(action.id.lowercased()) || hostCall && action.id == "ability.save"
                || (purpose == .opening && action.authored && named.contains(action.tool.lowercased()))
        }
        func rankingFailure(_ detail: String) -> ToolFailureError {
            ToolFailureError(detail, effects: .none, owner: "action discovery",
                nextCall: ToolFailureError.call("app", ["page": .string("settings")]), code: "action_ranking_unavailable",
                instruction: """
                    Read settings for memory search model status and repair the reported model or action-index fault, then repeat discovery.
                    """, recovery: .repair)
        }
        var scoreIndex = [Int?](repeating: nil, count: texts.count)
        var similarities = [Double]()
        similarities.reserveCapacity(texts.count)
        var actionGaps: [String: String] = [:]
        var pageGaps: [String: String] = [:]
        var timings: [String: JSONValue] = [:]
        defer { TurnTraceBus.fireFromContext(kind: "context.ranking.summary", payload: .object(["stageMs": .object(timings)]), turn: turn) }
        do {
            let indexStart = DispatchTime.now().uptimeNanoseconds
            let indexed = try await memory.indexedActionVectors(texts, turn: turn)
            timings["index_read"] = .int(Int64((DispatchTime.now().uptimeNanoseconds - indexStart) / 1_000_000))
            let missing = indexed.vectors.indices.filter { indexed.vectors[$0] == nil && indexed.unembeddable[$0] == nil }
            let embeddingStart = DispatchTime.now().uptimeNanoseconds
            let embedded = try await memory.embedForDerivedContextItemsWithEpoch([positive] + missing.map { texts[$0] })
            timings["embedding"] = .int(Int64((DispatchTime.now().uptimeNanoseconds - embeddingStart) / 1_000_000))
            guard embedded.epoch == indexed.epoch, embedded.items.count == 1 + missing.count else {
                if turn?.doorPreview == nil { await memory.requestActionIndexUpdate() }
                throw rankingFailure("Action-index and query epochs differ or prediction outcomes are missing.")
            }
            guard case .vector(let ask) = embedded.items[0] else {
                throw rankingFailure("The action search query is unembeddable: \(embedded.items[0]).")
            }
            var vectors = indexed.vectors
            var gaps = indexed.unembeddable
            for (offset, item) in zip(missing, embedded.items.dropFirst(1)) {
                switch item {
                case .vector(let vector): vectors[offset] = vector
                case .unembeddable(let reason): gaps[offset] = reason
                }
            }
            try VectorMath.requireUsable(ask)
            let comparison = VectorMath.CosineQuery(ask)
            for offset in vectors.indices {
                let isAction = offset < actions.count
                let id = isAction ? actions[offset].id : pageList[offset - actions.count].id
                if let reason = gaps[offset] {
                    if isAction { actionGaps[id] = reason } else { pageGaps[id] = reason }
                    TurnTraceBus.fireFromContext(kind: "context.ranking.gap", payload: .object([
                        (isAction ? "action" : "page"): .string(id), "reason": .string(reason),
                        "epoch": .string(indexed.epoch.rawValue)
                    ]), turn: turn)
                    continue
                }
                guard let vector = vectors[offset] else {
                    throw rankingFailure("Discovery has no prediction outcome for \(id).")
                }
                try VectorMath.requireUsable(vector, dimensions: ask.count)
                scoreIndex[offset] = similarities.count
                similarities.append(comparison.score(vector))
            }
        } catch let failure as ToolFailureError where failure.failureCode == "action_ranking_unavailable" { throw failure }
        catch { throw rankingFailure(error.localizedDescription) }
        let standings = VectorMath.standout(similarities)
        let bar = ContextSelectionConfiguration.memoryStandoutDeviations
        let opening = purpose == .opening
        let semanticOnlyBar = opening ? VectorMath.chanceBar(among: similarities.count) : bar
        let requested = Set(asked)
        func standsOut(_ index: Int, supported: Bool = false) -> Bool {
            standings[index].map { $0 >= (supported ? bar : semanticOnlyBar) } == true
        }
        var bestItems: [String: (action: AppAction, similarity: Double)] = [:]
        var ranked: [(offset: Int, action: AppAction, explicit: Bool, related: Bool, semantic: Bool, similarity: Double, own: Int,
                      lexical: Int, further: Int)] = []
        for (offset, action) in actions.enumerated() where !excluded.contains(action.id) {
            guard let index = scoreIndex[offset] else { continue }
            let similarity = similarities[index]
            let explicit = isExplicit(action), related = identified.contains(action.id)
            let names = matchWords(opening ? action.id : action.id + " " + action.label)
            let further = hits(names, beyond)
            let semantic = standsOut(index, supported: further > 0 || related)
            if action.isItemRead, let item = action.input["item"]?.stringValue,
               semantic || hits(matchWords(item), opening ? beyond : asked) > 0,
               (bestItems[action.page].map { similarity > $0.similarity } ?? true) {
                bestItems[action.page] = (action, similarity)
            }
            let onPage = pagesNamed.contains(action.page) && !action.isItemRead
            let lexical: Int
            if opening {
                guard explicit || semantic ||
                    (further > 0 && (onPage || names.isSubset(of: requested))) else { continue }
                lexical = further
            } else {
                var terms = matchWords(texts[offset])
                if !action.isItemRead, !action.warn.isEmpty { terms.formUnion(matchWords(action.warn)) }
                lexical = hits(terms, asked)
                guard explicit || related || onPage || lexical > 0 || semantic else { continue }
            }
            ranked.append((offset, action, explicit, related, semantic, similarity, hits(names, asked), lexical, further))
        }
        let rankedPages = pageList.enumerated().compactMap { (index, page) -> (page: QuietToolPage, similarity: Double)? in
            let offset = actions.count + index
            guard let score = scoreIndex[offset], pagesNamed.contains(page.id) || standsOut(score) else { return nil }
            return (page, similarities[score])
        }.sorted {
            let leftNamed = pagesNamed.contains($0.page.id), rightNamed = pagesNamed.contains($1.page.id)
            if leftNamed != rightNamed { return leftNamed }
            if $0.similarity != $1.similarity { return $0.similarity > $1.similarity }
            return $0.page.id < $1.page.id
        }.map { $0.page }
        let ordered = ranked.sorted {
            if $0.explicit != $1.explicit { return $0.explicit }
            if $0.related != $1.related { return $0.related }
            if purpose != .find || $0.related, $0.similarity != $1.similarity { return $0.similarity > $1.similarity }
            let leftPage = pagesNamed.contains($0.action.page) && !$0.action.isItemRead && (onlyPages || $0.further > 0)
            let rightPage = pagesNamed.contains($1.action.page) && !$1.action.isItemRead && (onlyPages || $1.further > 0)
            if leftPage != rightPage { return leftPage }
            if leftPage {
                if $0.further != $1.further { return $0.further > $1.further }
                return $0.own != $1.own ? $0.own > $1.own : $0.offset < $1.offset
            }
            if $0.semantic != $1.semantic { return $0.semantic }
            if $0.own != $1.own { return $0.own > $1.own }
            if $0.similarity != $1.similarity { return $0.similarity > $1.similarity }
            if $0.lexical != $1.lexical { return $0.lexical > $1.lexical }
            return $0.offset < $1.offset
        }
        return (ordered.map(\.action).reduce(into: (seen: Set<String>(), kept: [AppAction]())) { result, action in
            if result.seen.insert(action.id).inserted { result.kept.append(action) }
        }.kept, rankedPages, bestItems.mapValues { $0.action }, actionGaps, pageGaps)
    }

    static func discoveryActions(_ actions: [AppAction]) -> [AppAction] {
        actions + [cognitionCapsuleRead].compactMap { $0 }
    }

    static func pageText(_ page: QuietToolPage) -> String {
        let items = AppDoorNames.items[page.id]?.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" } ?? []
        return ([page.id, page.title, page.summary] + items).joined(separator: " ")
    }

    typealias ActionNames = [String: Set<String>]

    static func actionNames(dataRoot: URL) throws -> ActionNames {
        var known = ActionNames()
        if let roster = try AgentPeerStore(dataRoot: dataRoot).rosterIfPresent() {
            let labels = try AgentConversationStore(dataRoot: dataRoot).namedLabels(for: Set(roster.peers.map { "peer:" + $0.id }))
            for peer in roster.peers {
                let host = peer.recipeID(recipes: roster.recipes).flatMap { roster.recipes.hostsByID[$0] }
                let sessions = peer.sessionCapabilities(host: host)
                var ids: Set<String> = ["agent.read", "agent.message", "agent.jobs"]
                ids.formUnion(sessions.filter { $0 != "message" })
                if sessions.contains("claude.sessions") { ids.insert("claude.worklog") }
                known[peer.name, default: []].formUnion(ids)
                for label in labels["peer:" + peer.id] ?? [] { known[label, default: []].formUnion(ids) }
            }
        }
        for helper in try BotDefinitionStore(dataRoot: dataRoot).list() {
            known[helper.name, default: []].formUnion(["bot.ask", "bot.list"])
        }
        return known
    }

    static func actionTexts(_ actions: [AppAction], pages: [String: QuietToolPage], known: ActionNames) -> [String] {
        var namesByAction: [String: [String]] = [:]
        for name in known.keys.sorted() {
            for id in known[name] ?? [] { namesByAction[id, default: []].append(name) }
        }
        let labels = namesByAction.mapValues { $0.joined(separator: ", ") }
        return actions.map { action in
            if action.isItemRead { return action.id.replacingOccurrences(of: "/", with: " ") + " " + action.label }
            let names = labels[action.id] ?? ""
            return [firstSentence(ToolNameAliases.foldedProse(action.schema?.description ?? foldSchemas[action.tool]?.description ?? action.label)),
                    action.id.replacingOccurrences(of: ".", with: " "), action.label,
                    action.scope, pages[action.page]?.title ?? action.page, pages[action.page]?.summary ?? "",
                    action.argSpecs.flatMap(\.names).joined(separator: " "),
                    names].joined(separator: " ")
        }
    }

    static func matchedActions(_ ranked: [AppAction]) -> [AppAction] {
        ranked.filter { !$0.isItemRead }
    }

    static func directMatchWords(_ words: [String]) -> [String] {
        words.filter { $0.count >= 2 && !RecallLexicalNormalization.stopWords.contains($0) }
    }

    static func hits(_ own: Set<String>, _ asked: [String]) -> Int {
        asked.reduce(0) { $0 + (own.contains($1) ? 1 : 0) }
    }
}
