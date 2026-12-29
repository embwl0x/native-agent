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
// Blueprint: | `AppActions+Ranking.swift` | One action and page ranking. Contact names follow their own session capabilities. Automatic suggestions need direct support or a standout match. The catalogue is the app's own English, so its filler words are English |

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
            let set = Set(normalized ? RecallLexicalNormalization.memoryWords(text) : words(text))
            if wordSets.count >= 4096 { wordSets.removeAll(keepingCapacity: true) }
            wordSets[key] = set
            return set
        }
    }

    static func namedPages(_ query: String, actions: [AppAction], pages: [String: QuietToolPage])
        -> (pages: Set<String>, whole: Bool, spoken: Set<String>) {
        func singular(_ word: String) -> String { word.count > 3 && word.hasSuffix("s") ? String(word.dropLast()) : word }
        var names: [[String]: Set<String>] = [:]
        func add(_ name: String, page: String) {
            let key = words(name).map(singular)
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
        let candidates = names.sorted { $0.key.count > $1.key.count }
        let said = words(query)
        let asked = said.map(singular)
        var result = Set<String>(), spoken = Set<String>(), offset = 0, whole = true
        while offset < asked.count {
            if let (phrase, owners) = candidates.first(where: { asked.dropFirst(offset).starts(with: $0.key) }) {
                if offset > 0 || asked.count == phrase.count {
                    result.formUnion(owners)
                    spoken.formUnion(said[offset..<offset + phrase.count])
                } else { whole = false }
                offset += phrase.count
            } else {
                whole = false
                offset += 1
            }
        }
        return (result, whole && !result.isEmpty, spoken)
    }

    enum RankingPurpose: Sendable {
        case suggestions, advice, find(MacIntegrationPermissionStore.Snapshot?)
    }

    static func ranked(_ query: String, pages: [String: QuietToolPage], dataRoot: URL, memory: MemoryStore,
                       inventory snapshot: Inventory? = nil, purpose: RankingPurpose = .suggestions, reading: ContextQueryEmbeddingValue? = nil, turn: Turn?)
        async throws -> (actions: [AppAction], pages: [QuietToolPage], items: [String: AppAction], apart: Set<String>, nearest: Bool) {
        let checked: Inventory
        if let snapshot { checked = snapshot } else { checked = try await inventory(dataRoot: dataRoot, turn: turn) }
        let actions = discoveryActions(checked.actions)
        let pageList = pages.values.sorted { $0.id < $1.id }
        let known = try actionNames(dataRoot: dataRoot)
        let texts = actionTexts(actions, pages: pages, known: known) + pageList.map(pageText)
        let tokens = named(query)
        var excluded = Set<String>()
        if tokens.contains(where: { $0.hasPrefix("-") }) {
            for action in actions where tokens.contains("-" + action.id.lowercased()) { excluded.insert(action.id.lowercased()) }
        }
        let terms = query.split(whereSeparator: \.isWhitespace).filter {
            !$0.hasPrefix("-") || !excluded.contains($0.dropFirst().lowercased())
        }
        let advice = if case .advice = purpose { true } else { false }
        let introducing = !advice && terms.first?.lowercased() == "find" && terms.count > 1
        if introducing { excluded.insert("find") }
        let positive = terms.dropFirst(introducing ? 1 : 0).joined(separator: " ")
        let (pagesNamed, onlyPages, pageWords) = namedPages(positive, actions: actions, pages: pages)
        func matchWords(_ text: String) -> Set<String> { wordSet(text, normalized: true) }
        let spoken = " " + words(positive).joined(separator: " ") + " "
        func mentioned(_ name: String) -> Bool {
            let phrase = words(name).joined(separator: " ")
            return !phrase.isEmpty && spoken.contains(" " + phrase + " ")
        }
        var identified = Set<String>()
        for (name, ids) in known where mentioned(name) { identified.formUnion(ids) }
        let hostCall = tokens.contains { $0.hasPrefix("host.") }
        func isExplicit(_ action: AppAction) -> Bool {
            tokens.contains(action.id.lowercased()) || hostCall && action.id == "ability.save"
        }
        func rankingFailure(_ detail: String) -> ToolFailureError {
            ToolFailureError(detail, effects: .none, owner: "action discovery",
                nextCall: ToolFailureError.call("app", ["page": .string("settings")]), code: "action_ranking_unavailable",
                instruction: """
                    Read settings for memory search model status and repair the reported model or action-index fault, then repeat discovery.
                    """, recovery: .repair)
        }
        let similarities: [Double], question: MeaningSearch.Question
        var timings: [String: JSONValue] = [:]
        defer { TurnTraceBus.fireFromContext(kind: "context.ranking.summary", payload: .object(["stageMs": .object(timings)]), turn: turn) }
        do {
            let indexStart = DispatchTime.now().uptimeNanoseconds
            let indexed = try await memory.indexedActionVectors(texts, turn: turn)
            timings["index_read"] = .int(Int64((DispatchTime.now().uptimeNanoseconds - indexStart) / 1_000_000))
            let missing = indexed.vectors.indices.filter { indexed.vectors[$0] == nil }
            let embeddingStart = DispatchTime.now().uptimeNanoseconds
            let search = try await memory.search([positive], reading: reading)
            guard search.epoch == indexed.epoch.rawValue, let ask = search.questions.first else {
                if turn?.doorPreview == nil { await memory.requestActionIndexUpdate() }
                throw rankingFailure("The action index and this query were embedded by different models.")
            }
            question = ask
            var vectors = indexed.vectors
            if !missing.isEmpty {
                let fill = try await memory.embedForDerivedContextWithEpoch(missing.map { texts[$0] })
                guard fill.epoch == indexed.epoch, fill.vectors.count == missing.count else {
                    throw rankingFailure("The search model changed or left the action index incomplete.")
                }
                for (offset, vector) in zip(missing, fill.vectors) { vectors[offset] = vector }
            }
            timings["embedding"] = .int(Int64((DispatchTime.now().uptimeNanoseconds - embeddingStart) / 1_000_000))
            similarities = vectors.map(ask.similarity)
        } catch is CancellationError { throw CancellationError() }
        catch let failure as ToolFailureError where failure.failureCode == "action_ranking_unavailable" { throw failure }
        catch { throw rankingFailure(error.localizedDescription) }
        let standings = VectorMath.standout(similarities)
        let bar = ContextSelectionConfiguration.memoryStandoutDeviations
        let chance = VectorMath.chanceBar(among: similarities.count)
        func standsOut(_ index: Int) -> Bool { standings[index].map { $0 >= bar } == true }
        var apart = Set<String>()
        var bestItems: [String: (action: AppAction, similarity: Double)] = [:]
        let beyond = question.terms.subtracting(RecallLexicalNormalization.memoryWords(pageWords.joined(separator: " ")))
        var ranked: [(offset: Int, priority: Int, score: Double, support: Int)] = []
        var nearest: (offset: Int, score: Double)?
        func consider(_ offset: Int, _ score: Double) {
            if nearest.map({ score > $0.score }) ?? true { nearest = (offset, score) }
        }
        for (offset, action) in actions.enumerated() where !excluded.contains(action.id.lowercased()) {
            let similarity = similarities[offset]
            let explicit = isExplicit(action), related = identified.contains(action.id)
            let names = matchWords(action.id + " " + action.label)
            let direct = !names.isDisjoint(with: beyond)
            let onPage = pagesNamed.contains(action.page) && !action.isItemRead
            let priority = explicit ? 3 : related ? 2 : onlyPages && onPage ? 1 : 0
            let match = question.match(similarity, words: names, standout: standsOut(offset))
            if action.isItemRead, let item = action.input["item"]?.stringValue,
               match.fits || !matchWords(item).isDisjoint(with: question.terms),
               (bestItems[action.page].map { similarity > $0.similarity } ?? true) {
                bestItems[action.page] = (action, similarity)
            }
            let strong = standings[offset].map { $0 >= chance } == true
            if explicit || related || onPage && direct || strong && match.fits { apart.insert(action.id) }
            var support = matchWords(texts[offset])
            if !action.isItemRead {
                if !action.warn.isEmpty { support.formUnion(matchWords(action.warn)) }
                for topic in action.topics { support.formUnion(matchWords(topic.words)) }
            }
            let hits = support.intersection(question.terms).count
            let score = related ? similarity : match.score
            consider(offset, score)
            let supported = hits > 0 && hits == question.terms.count && !names.isDisjoint(with: question.terms)
            guard priority > 0 || match.fits || supported || onPage && direct
                    || advice && (hits > 0 || standsOut(offset)) else { continue }
            ranked.append((offset, priority, score, hits))
        }
        var rooms: [(page: QuietToolPage, named: Bool, score: Double)] = []
        for (index, page) in pageList.enumerated() {
            let offset = actions.count + index
            let named = pagesNamed.contains(page.id) && onlyPages
            let match = question.match(similarities[offset], words: matchWords(page.id + " " + page.title), standout: standsOut(offset))
            consider(offset, match.score)
            guard named || match.fits else { continue }
            if named || standings[offset].map({ $0 >= chance }) == true { apart.insert(page.id) }
            rooms.append((page, named, match.score))
        }
        if ranked.isEmpty, rooms.isEmpty, let nearest {
            if nearest.offset < actions.count { return ([actions[nearest.offset]], [], [:], [], true) }
            return ([], [pageList[nearest.offset - actions.count]], [:], [], true)
        }
        rooms.sort {
            if $0.named != $1.named { return $0.named }
            return $0.score != $1.score ? $0.score > $1.score : $0.page.id < $1.page.id
        }
        ranked.sort {
            if $0.priority != $1.priority { return $0.priority > $1.priority }
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.support != $1.support { return $0.support > $1.support }
            return $0.offset < $1.offset
        }
        var seen = Set<String>()
        var ordered = ranked.map { actions[$0.offset] }.filter { seen.insert($0.id).inserted }
        if case .find(let permissions) = purpose {
            ordered = findOrder(ordered, query: query, named: tokens, actions: actions, pages: pages, permissions: permissions)
        }
        return (ordered, rooms.map(\.page), bestItems.mapValues { $0.action }, apart, false)
    }

    private static func findOrder(_ ranked: [AppAction], query: String, named: Set<String>, actions: [AppAction],
                                  pages: [String: QuietToolPage], permissions: MacIntegrationPermissionStore.Snapshot?) -> [AppAction] {
        let words = Self.words(query.replacingOccurrences(of: "[\"“][^\"”]*[\"”]", with: " ", options: .regularExpression))
        let noteRequest = ["make", "create", "write"].contains { words.starts(with: [$0, "a", "note"]) }
        if noteRequest || words == ["note"] {
            let tail = words.dropFirst(3)
            let hasText = tail.first.map { ["called", "named", "titled", "about", "saying", "with", "that"].contains($0) } == true
            let markers: Set<String> = ["in", "into", "inside", "on", "to", "under", "at", "for"]
            let destination = hasText ? tail.drop(while: { !markers.contains($0) }) : tail
            let preferred: [AppAction]
            if destination.isEmpty {
                preferred = ranked.filter { action in
                    guard action.id == "notes.create", let gate = action.schema?.macIntegration else { return false }
                    return permissions?.allows(gate.integration, mode: gate.mode) == true
                }
            } else {
                let destinations = Self.namedPages(destination.joined(separator: " "), actions: actions,
                                                  pages: pages).pages
                preferred = ranked.filter { !$0.isItemRead && destinations.contains($0.page) }
            }
            let first = ranked.prefix { named.contains($0.id.lowercased()) }
            let promoted = preferred.filter { !named.contains($0.id.lowercased()) }
            let promotedIDs = Set(promoted.map(\.id))
            return Array(first) + promoted + ranked.dropFirst(first.count).filter { !promotedIDs.contains($0.id) }
        }
        return ranked
    }

    static func canOpenBare(page: String, item: String) -> Bool {
        page != "cognition" || item != "capsule"
    }

    private static let discoveryItems: (bare: [AppAction], qualified: [AppAction]) = {
        func read(_ page: String, _ item: String, _ title: String) -> AppAction {
            AppAction(page + "/" + item, page, title, answers: OpenAnswer.self,
                tool: "app_page_read", input: ["page": .string(page), "item": .string(item)], read: true)
        }
        var bare: [AppAction] = [], qualified: [AppAction] = []
        for (page, names) in AppDoorNames.items.sorted(by: { $0.key < $1.key }) {
            for (item, title) in names.sorted(by: { $0.key < $1.key }) where !item.contains("<") {
                let row = read(page, item, title)
                if canOpenBare(page: page, item: item) { bare.append(row) }
                else { qualified.append(row) }
            }
        }
        for id in PlanUse.readable {
            let name = ProviderInfo.shownName(id, runtime: id)
            qualified.append(read("providers", id, "\(name) usage, what’s left, credits and reset dates when available"))
        }
        return (bare, qualified)
    }()

    static func discoveryItem(_ key: String) -> AppAction? {
        discoveryActions([]).first { $0.id.lowercased() == key }
    }

    static func discoveryActions(_ actions: [AppAction]) -> [AppAction] {
        discoveryItems.bare + actions + discoveryItems.qualified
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
                if peer.worklog(host: host) != nil { ids.insert("claude.worklog") }
                for name in [peer.name] + (peer.alsoCalled ?? []) { known[name, default: []].formUnion(ids) }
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

    static func hits(_ own: Set<String>, _ asked: [String]) -> Int {
        asked.reduce(0) { $0 + (own.contains($1) ? 1 : 0) }
    }
}
