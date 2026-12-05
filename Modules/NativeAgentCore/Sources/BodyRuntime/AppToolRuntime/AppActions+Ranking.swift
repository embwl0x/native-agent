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
// Blueprint: | `AppActions+Ranking.swift` | Exact ids/pages precede checked semantic matches; item gaps stay local |

extension AppActions {
    static func named(_ text: String) -> Set<String> {
        Set(text.lowercased().split(whereSeparator: { $0.isWhitespace || ",;!?()".contains($0) })
            .map { String($0.hasPrefix("+") ? $0.dropFirst() : $0[...]) })
    }

    static func words(_ text: String) -> [String] {
        text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    static func intentWords(_ text: String) -> [String] { Array(Set(words(text))).sorted() }

    static func wordSet(_ text: String) -> Set<String> {
        wordSets.withLock { wordSets in
            if let known = wordSets[text] { return known }
            let set = Set(words(text))
            if wordSets.count >= 4096 { wordSets.removeAll(keepingCapacity: true) }
            wordSets[text] = set
            return set
        }
    }
    private static let wordSets = Mutex<[String: Set<String>]>([:])

    /// Prefer the longest whole-token page name at a position so a compound name does not also select its shorter page. A name that opens a
    /// longer ask is its verb ("Make a helper"), so it does not name its page; meaning still ranks that page.
    static func namedPages(_ query: String, actions: [AppAction], pages: [String: QuietToolPage]) -> Set<String> {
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
        let asked = words(query).map(singular)
        var result = Set<String>(), offset = 0
        while offset < asked.count {
            if let match = candidates.first(where: { asked.dropFirst(offset).starts(with: $0.words) }) {
                if offset > 0 || asked.count == match.words.count { result.formUnion(match.pages) }
                offset += match.words.count
            } else { offset += 1 }
        }
        return result
    }

    static func ranked(_ query: String, pages: [String: QuietToolPage], dataRoot: URL, memory: SwiftNativeMemoryV2,
                       inventory snapshot: (actions: [AppAction], authored: [AppAction])? = nil, intentOnly: Bool = false, turn: Turn?)
        async throws -> (actions: [AppAction], pages: [QuietToolPage], items: [String: AppAction], gaps: [String: String], pageGaps: [String: String]) {
        let checked: (actions: [AppAction], authored: [AppAction])
        if let snapshot { checked = snapshot } else { checked = try await inventory(dataRoot: dataRoot, turn: turn) }
        let actions = discoveryActions(checked.actions)
        let pageList = pages.values.sorted { $0.id < $1.id }
        let texts = try actionTexts(actions, pages: pages, dataRoot: dataRoot) + pageList.map(pageText)
        let tokens = named(query)
        let excluded = Set(actions.map(\.id).filter { tokens.contains("-" + $0.lowercased()) })
        let named = tokens
        let positive = query.split(whereSeparator: \.isWhitespace).filter {
            !excluded.contains(String($0.dropFirst())) || !$0.hasPrefix("-")
        }.joined(separator: " ")
        let asked = intentWords(positive)
        let pagesNamed = namedPages(positive, actions: actions, pages: pages)
        let known = try actionNames(dataRoot: dataRoot)
        let spoken = " " + words(positive).joined(separator: " ") + " "
        let identified = Set(actions.filter { action in
            knownNames(of: action, in: known).contains { name in
                let phrase = words(name).joined(separator: " ")
                return !phrase.isEmpty && spoken.contains(" " + phrase + " ")
            }
        }.map(\.id))
        let hostCall = named.contains { $0.hasPrefix("host.") }
        func isNamed(_ action: AppAction) -> Bool {
            named.contains(action.id.lowercased()) || identified.contains(action.id) || hostCall && action.id == "ability.save"
        }
        func rankingFailure(_ detail: String) -> ToolFailureError {
            ToolFailureError(detail, effects: .none, owner: "action discovery",
                nextCall: ToolFailureError.call("app", ["page": .string("settings")]), code: "action_ranking_unavailable",
                instruction: """
                    Read settings for memory search model status and repair the reported model or action-index fault, then repeat discovery.
                    """, recovery: .repair)
        }
        var similarityByOffset: [Int: Double] = [:]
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
                similarityByOffset[offset] = VectorMath.cosine(ask, vector)
            }
        } catch let failure as ToolFailureError where failure.failureCode == "action_ranking_unavailable" { throw failure }
        catch { throw rankingFailure(error.localizedDescription) }
        let offsets = similarityByOffset.keys.sorted()
        let similarities = offsets.compactMap { similarityByOffset[$0] }
        let standings = Dictionary(uniqueKeysWithValues: zip(offsets, VectorMath.standout(similarities)))
        let bar = ContextSelectionConfiguration.memoryStandoutDeviations
        func standsOut(_ offset: Int) -> Bool {
            standings[offset].flatMap { $0 }.map { $0 >= bar } == true
        }
        var bestItems: [String: (action: AppAction, similarity: Double)] = [:]
        var ranked: [(offset: Int, action: AppAction, semantic: Bool, similarity: Double, own: Int, lexical: Int)] = []
        for (offset, action) in actions.enumerated() where !excluded.contains(action.id) {
            guard let similarity = similarityByOffset[offset] else { continue }
            let lexical = hits(wordSet(texts[offset]), asked)
            let own = hits(ownWords(action), asked)
            let semantic = standsOut(offset)
            if action.isItemRead, let item = action.input["item"]?.stringValue,
               semantic || hits(wordSet(item), asked) > 0,
               (bestItems[action.page].map { similarity > $0.similarity } ?? true) {
                bestItems[action.page] = (action, similarity)
            }
            if isNamed(action) || (pagesNamed.contains(action.page) && !action.isItemRead) || lexical > 0 || semantic {
                ranked.append((offset, action, semantic, similarity, own, lexical))
            }
        }
        let rankedPages = pageList.enumerated().compactMap { (index, page) -> (page: QuietToolPage, similarity: Double)? in
            let offset = actions.count + index
            guard let similarity = similarityByOffset[offset], pagesNamed.contains(page.id) || standsOut(offset) else { return nil }
            return (page, similarity)
        }.sorted {
            let leftNamed = pagesNamed.contains($0.page.id), rightNamed = pagesNamed.contains($1.page.id)
            if leftNamed != rightNamed { return leftNamed }
            if $0.similarity != $1.similarity { return $0.similarity > $1.similarity }
            return $0.page.id < $1.page.id
        }.map { $0.page }
        return (ranked.sorted {
            // An unknown id is an intent, not an exact page request: "desk list" must not promote a ledger just for saying "list".
            let leftNamed = isNamed($0.action), rightNamed = isNamed($1.action)
            if leftNamed != rightNamed { return leftNamed }
            if intentOnly, $0.similarity != $1.similarity { return $0.similarity > $1.similarity }
            let leftPage = pagesNamed.contains($0.action.page) && !$0.action.isItemRead
            let rightPage = pagesNamed.contains($1.action.page) && !$1.action.isItemRead
            if leftPage != rightPage { return leftPage }
            if leftPage { return $0.own != $1.own ? $0.own > $1.own : $0.offset < $1.offset }
            if $0.semantic != $1.semantic { return $0.semantic }
            if $0.own != $1.own { return $0.own > $1.own }
            if $0.similarity != $1.similarity { return $0.similarity > $1.similarity }
            if $0.lexical != $1.lexical { return $0.lexical > $1.lexical }
            return $0.offset < $1.offset
        }.map(\.action).reduce(into: (seen: Set<String>(), kept: [AppAction]())) { result, action in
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

    static func actionNames(dataRoot: URL) throws -> (contacts: [String], helpers: [String]) {
        let peers = try AgentPeerStore(dataRoot: dataRoot).list()
        let labels = try AgentConversationStore(dataRoot: dataRoot).namedLabels(for: Set(peers.map { "peer:" + $0.id }))
        return (Set(peers.map(\.name) + labels).sorted(), try BotDefinitionStore(dataRoot: dataRoot).list().map(\.name))
    }

    static func knownNames(of action: AppAction, in known: (contacts: [String], helpers: [String])) -> [String] {
        ["agent.read", "agent.message", "agent.jobs", "claude.worklog"].contains(action.id) ? known.contacts
            : (["bot.ask", "bot.list"].contains(action.id) ? known.helpers : [])
    }

    static func actionTexts(_ actions: [AppAction], pages: [String: QuietToolPage], dataRoot: URL) throws -> [String] {
        let known = try actionNames(dataRoot: dataRoot)
        return actions.map { action in
            if action.isItemRead { return action.id.replacingOccurrences(of: "/", with: " ") + " " + action.label }
            let names = knownNames(of: action, in: known)
            return [firstSentence(ToolNameAliases.foldedProse(action.schema?.description ?? foldSchemas[action.tool]?.description ?? action.label)),
                    action.id.replacingOccurrences(of: ".", with: " "), action.label,
                    action.scope, pages[action.page]?.title ?? action.page, pages[action.page]?.summary ?? "",
                    action.argSpecs.flatMap(\.names).joined(separator: " "),
                    names.joined(separator: ", ")].joined(separator: " ")
        }
    }

    static func matchedActions(_ ranked: [AppAction]) -> [AppAction] {
        var seen = Set<String>()
        return ranked.filter { !$0.isItemRead && seen.insert($0.id).inserted }
    }

    /// Identity and authored label comparisons must not stem tokens or expand aliases.
    static func ownWords(_ action: AppAction) -> Set<String> { wordSet(action.id + " " + action.label) }

    static func hits(_ own: Set<String>, _ asked: [String]) -> Int {
        asked.filter { own.contains($0) }.count
    }
}
