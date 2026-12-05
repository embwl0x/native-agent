import Foundation
import MindCore
import NativeAgentCore
import PersistenceCore
import SenseCore
import NativeAgentShared
// Blueprint: | `AppActions+ComesToMind.swift` | The ask's nearest reads among the agent's own parts, ranked as find ranks, for the turn's context |

extension AppActions {
    static func comesToMind(_ ask: String, pages: PartFaces?, dataRoot: URL, turn: Turn) async -> String {
        let ask = ask.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ask.isEmpty else { return "" }
        do {
            guard let pages else {
                throw ToolFailureError("The app door has not started.", effects: .none, code: "app_unattached")
            }
            let descriptions = [QuietToolPage.inbox] + QuietToolPage.all + (try await pages.authoredPageDescriptions())
            let index = Dictionary(descriptions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let inventory = try await AppActions.inventory(dataRoot: dataRoot, turn: turn)
            let ranking = try await ranked(ask, pages: index, dataRoot: dataRoot, memory: SwiftNativeMemoryV2.resolvedOwner(dataRoot: dataRoot),
                inventory: inventory, intentOnly: true, turn: turn)
            let rank = Dictionary(ranking.actions.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
            func acts(_ page: String) -> String {
                let ids = inventory.actions.filter { $0.page == page && !$0.read && !$0.isItemRead }.map(\.id).enumerated()
                    .sorted { (rank[$0.element] ?? Int.max, $0.offset) < (rank[$1.element] ?? Int.max, $1.offset) }.map(\.element).prefix(8)
                return ids.isEmpty ? "" : " Acts here: " + ids.joined(separator: ", ") + "."
            }
            let top = matchedActions(ranking.actions).prefix(6)
            let reads = top.filter(\.read).prefix(4).compactMap { action in
                (try? action.arguments.projection(action).form.get()).map { "- \($0) \(action.label)" }
            }
            let onScreen = Set(SidebarItem.allCases.flatMap { [SidebarItem.doorPage($0), SidebarItem.shellHome(for: $0)?.tab.lowercased()] }
                .compactMap { $0 })
            var named = Set<String>()
            let rooms = (Array(ranking.pages.prefix(2)) + top.compactMap { index[$0.page] })
                .filter { named.insert($0.id).inserted }.prefix(2).map { page in
                    if let action = ranking.items[page.id], let item = action.input["item"]?.stringValue {
                        return "- {\"page\":\"\(page.id)\",\"item\":\"\(item)\"} \(page.title): \(firstSentence(action.label))"
                    }
                    let show = onScreen.contains(page.id) ? " To put it on the user's screen: page.show {\"page\":\"\(page.id)\"}." : ""
                    return "- {\"page\":\"\(page.id)\"} \(page.title): \(page.summary)\(show)\(acts(page.id))"
                }
            let source = top.first { !$0.read && $0.part != nil }?.part.map { "- ability.read {\"id\":\"\($0)\"} How \($0) is made and what it reads" }
            let lines = reads + (source.map { [$0] } ?? []) + rooms
            TurnTraceBus.fireFromContext(kind: "context.parts", payload: .object(["lines": .array(lines.map(JSONValue.string))]), turn: turn)
            guard !lines.isEmpty else { return "" }
            return "Parts of me this ask touches. Run a read before answering, never offer it.\n" + lines.joined(separator: "\n")
        } catch {
            TurnTraceBus.fireFromContext(kind: "context.parts.unavailable", payload: .object(["reason": .string(error.localizedDescription)]),
                turn: turn)
            return ""
        }
    }
}
