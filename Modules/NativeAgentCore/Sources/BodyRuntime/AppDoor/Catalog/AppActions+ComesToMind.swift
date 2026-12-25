import Foundation
import MindCore
import NativeAgentCore
import PersistenceCore
import SenseCore
import NativeAgentShared
// Blueprint: | `AppActions+ComesToMind.swift` | What an ask is offered at its opening: what asks like it used and what the agent does most lately, and for an ask with nothing near it what `find` sets apart by likeness, with the way the last such ask went; only what the hand does not hold |

extension AppActions {
    typealias PartsInMind = (named: Set<String>, ranked: [String])

    static func lineForm(_ action: AppAction) -> String? {
        guard let form = try? action.arguments.projection(action).form.get(), form.count <= 100,
              !form.contains(where: \.isNewline) else { return nil }
        return form
    }

    typealias Suggestions = @Sendable ([LLMToolSchema]) -> (text: String, parts: PartsInMind)

    static func comesToMind(_ ask: String, met: Met?, pages: PartFaces?, dataRoot: URL, turn: Turn) async -> Suggestions {
        let ask = ask.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ask.isEmpty else { return { _ in ("", ([], [])) } }
        do {
            guard let pages else {
                throw ToolFailureError("The app door has not started.", effects: .none, code: "app_unattached")
            }
            let descriptions = [QuietToolPage.inbox] + QuietToolPage.all + (try await pages.authoredPageDescriptions())
            let index = Dictionary(descriptions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let inventory = try await AppActions.inventory(dataRoot: dataRoot, turn: turn)
            let spoken = AppActions.named(ask)
            var actions: [AppAction], pagesNear: [QuietToolPage] = [], items: [String: AppAction] = [:]
            if let met, met.familiar {
                let known = discoveryActions(inventory.actions)
                actions = known.filter { spoken.contains($0.id.lowercased()) }
                actions += met.used(among: known.filter { !spoken.contains($0.id.lowercased()) })
            } else {
                let ranking = try await ranked(ask, pages: index, dataRoot: dataRoot, memory: MemoryStore.resolvedOwner(dataRoot: dataRoot),
                    inventory: inventory, turn: turn)
                actions = ranking.actions.filter {
                    ranking.apart.contains($0.id) && (spoken.contains($0.id.lowercased()) || met?.rests($0.id) != true)
                }
                (pagesNear, items) = (ranking.pages.filter { ranking.apart.contains($0.id) }, ranking.items)
            }
            let offered = actions
            let way = try met?.way(among: inventory.actions)
            return { [pagesNear, items] schemas in
                let held = AppToolExecutor.Hand.forms(in: schemas)
                var inMind = Set<String>()
                let near = matchedActions(offered).prefix { held[$0.id] == nil }.prefix(3).compactMap { action -> String? in
                    guard let form = try? action.arguments.projection(action).form.get() else { return nil }
                    let what = action.brief.isEmpty ? action.label : action.brief
                    let line = "- " + form + (what.isEmpty ? "" : " " + what) + (action.read ? action.answering : "")
                    met?.offer(action.id, in: line, wholeLine: true)
                    inMind.insert(action.id)
                    return line
                }
                let rooms = pagesNear.prefix(2).map { page in
                    let title = page.title.lowercased() == page.id ? "" : " " + page.title
                    if let action = items[page.id], let item = action.input["item"]?.stringValue {
                        return "- {\"page\":\"\(page.id)\",\"item\":\"\(item)\"}\(title) \(firstSentence(action.label))"
                    }
                    return "- {\"page\":\"\(page.id)\"}\(title) \(page.summary)"
                }
                let lines = near + rooms
                TurnTraceBus.fireFromContext(kind: "context.parts", payload: .object(["lines": .array(lines.map(JSONValue.string))]), turn: turn)
                let own = offered.filter(\.authored)
                for action in own where !action.read || !inMind.contains(action.id) { met?.offer(action.id, in: "- " + (lineForm(action) ?? action.id)) }
                let touched = lines.isEmpty ? nil : "Parts of me this ask touches:\n" + lines.joined(separator: "\n")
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
