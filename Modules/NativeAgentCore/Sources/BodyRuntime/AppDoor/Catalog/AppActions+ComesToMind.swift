import Foundation
import MindCore
import NativeAgentCore
import PersistenceCore
import SenseCore
import NativeAgentShared
// Blueprint: | `AppActions+ComesToMind.swift` | What an ask is offered at its opening: what asks like it used and what the agent does most lately, and for an ask with nothing near it what `find` sets apart by likeness, with the way the last such ask went; only what the hand does not hold, by its name alone |

extension AppActions {
    typealias PartsInMind = (named: Set<String>, ranked: [String])

    static func lineForm(_ action: AppAction) -> String? {
        guard let form = try? action.arguments.projection(action).form.get(), form.count <= 100,
              !form.contains(where: \.isNewline) else { return nil }
        return form
    }

    typealias Suggestions = @Sendable ([LLMToolSchema]) -> (text: String, parts: PartsInMind)

    static func comesToMind(_ ask: String, met: Met?, reading: ContextQueryEmbeddingValue? = nil, pages: PartFaces?, dataRoot: URL, turn: Turn) async -> Suggestions {
        let ask = ask.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ask.isEmpty else { return { _ in ("", ([], [])) } }
        do {
            guard let pages else {
                throw ToolFailureError("The app door has not started.", effects: .none, code: "app_unattached")
            }
            let familiar = met?.familiar == true
            if familiar, let failure = await pages.authoredPageCatalog().failure {
                throw ToolFailureError(failure.message, effects: .none, code: failure.code)
            }
            let authored: [QuietToolPage] = familiar ? [] : try await pages.authoredPageDescriptions()
            let inventory = try await AppActions.inventory(dataRoot: dataRoot, turn: turn)
            let spoken = AppActions.named(ask)
            var actions: [AppAction] = [], pagesNear: [QuietToolPage] = [], items: [String: AppAction] = [:]
            if let met, familiar {
                var remaining: [AppAction] = []
                for action in discoveryActions(inventory.actions) {
                    if spoken.contains(action.id.lowercased()) { actions.append(action) }
                    else { remaining.append(action) }
                }
                actions += met.used(among: remaining)
            } else {
                let descriptions = [QuietToolPage.inbox] + QuietToolPage.all + authored
                let index = Dictionary(descriptions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                let ranking = try await ranked(ask, pages: index, dataRoot: dataRoot, memory: MemoryStore.resolvedOwner(dataRoot: dataRoot),
                    inventory: inventory, reading: reading, turn: turn)
                actions = ranking.actions.filter {
                    ranking.apart.contains($0.id) && (spoken.contains($0.id.lowercased()) || met?.rests($0.id) != true)
                }
                (pagesNear, items) = (ranking.pages.filter { ranking.apart.contains($0.id) }, ranking.items)
            }
            let offered = actions
            let way = try met?.way(among: inventory.actions)
            return { [pagesNear, items] schemas in
                let held = AppToolExecutor.Hand.forms(in: schemas)
                let near = matchedActions(offered).prefix { held[$0.id] == nil }.prefix(3).map(\.id), inMind = Set(near)
                let rooms = pagesNear.prefix(2).map { page in
                    let item = items[page.id]?.input["item"]?.stringValue.map { ",\"item\":\"\($0)\"" } ?? ""
                    return "{\"page\":\"\(page.id)\"\(item)}"
                }
                let names = near + rooms, touched = names.isEmpty ? nil : "Near this ask (find opens one): " + names.joined(separator: ", ")
                if let touched { for id in near { met?.offer(id, in: touched, wholeLine: true) } }
                TurnTraceBus.fireFromContext(kind: "context.parts", payload: .object(["lines": .array(names.map(JSONValue.string))]), turn: turn)
                let own = offered.filter(\.authored)
                for action in own where !action.read || !inMind.contains(action.id) { met?.offer(action.id, in: "- " + (lineForm(action) ?? action.id)) }
                return ([way, touched].compactMap { $0 }.joined(separator: "\n\n"),
                        (named: inMind, ranked: own.map(\.id)))
            }
        } catch {
            TurnTraceBus.fireFromContext(kind: "context.parts.unavailable", payload: .object(["reason": .string(error.localizedDescription)]),
                turn: turn)
            return { _ in ("", ([], [])) }
        }
    }
}
