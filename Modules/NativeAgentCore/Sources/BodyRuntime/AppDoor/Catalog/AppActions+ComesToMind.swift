import Foundation
import MindCore
import NativeAgentCore
import PersistenceCore
import SenseCore
import NativeAgentShared
// Blueprint: | `AppActions+ComesToMind.swift` | The ask's nearest reads among the agent's own parts, ranked as find ranks, for the turn's context |

extension AppActions {
    typealias PartsInMind = (named: Set<String>, ranked: [String])

    static func lineForm(_ action: AppAction) -> String? {
        guard let form = try? action.arguments.projection(action).form.get(), form.count <= 100,
              !form.contains(where: \.isNewline) else { return nil }
        return form
    }

    static func comesToMind(_ ask: String, pages: PartFaces?, dataRoot: URL, turn: Turn) async -> (text: String, parts: PartsInMind) {
        let ask = ask.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ask.isEmpty else { return ("", ([], [])) }
        do {
            guard let pages else {
                throw ToolFailureError("The app door has not started.", effects: .none, code: "app_unattached")
            }
            let descriptions = [QuietToolPage.inbox] + QuietToolPage.all + (try await pages.authoredPageDescriptions())
            let index = Dictionary(descriptions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let inventory = try await AppActions.inventory(dataRoot: dataRoot, turn: turn)
            let ranking = try await ranked(ask, pages: index, dataRoot: dataRoot, memory: MemoryStore.resolvedOwner(dataRoot: dataRoot),
                inventory: inventory, purpose: .opening, turn: turn)
            let requested = Set(words(ask))
            func acts(_ page: String) -> (line: String, ids: [String]) {
                let actions = ranking.actions.filter { $0.page == page && !$0.read && !$0.isItemRead }.sorted {
                    wordSet($0.id).isSubset(of: requested) && !wordSet($1.id).isSubset(of: requested)
                }
                guard !actions.isEmpty else { return ("", []) }
                var shown = actions.prefix(8).map { (id: $0.id, form: lineForm($0) ?? $0.id) }
                while true {
                    let remaining = actions.count - shown.count
                    let list = shown.map { $0.form } + (remaining > 0 ? ["+\(remaining) more"] : [])
                    let line = " Acts here: " + list.joined(separator: ", ") + "."
                    if shown.isEmpty || line.count <= 240 { return (line, shown.map { $0.id }) }
                    shown.removeLast()
                }
            }
            let top = matchedActions(ranking.actions).prefix(6)
            let readLines = top.filter(\.read).prefix(4).compactMap { action in
                (try? action.arguments.projection(action).form.get()).map { (id: action.id, line: "- \($0) \(action.label)" + action.answering) }
            }
            let reads = readLines.map { $0.line }
            var inMind = Set(readLines.map { $0.id })
            let onScreen = Set(SidebarItem.allCases.flatMap { [SidebarItem.doorPage($0), SidebarItem.shellHome(for: $0)?.tab.lowercased()] }
                .compactMap { $0 })
            var named = Set<String>()
            let rooms = (Array(ranking.pages.prefix(2)) + top.compactMap { index[$0.page] })
                .filter { named.insert($0.id).inserted }.prefix(2).map { page in
                    if let action = ranking.items[page.id], let item = action.input["item"]?.stringValue {
                        return "- {\"page\":\"\(page.id)\",\"item\":\"\(item)\"} \(page.title): \(firstSentence(action.label))"
                    }
                    let show = onScreen.contains(page.id) ? " To put it on the user's screen: page.show {\"page\":\"\(page.id)\"}." : ""
                    let here = acts(page.id)
                    inMind.formUnion(here.ids)
                    return "- {\"page\":\"\(page.id)\"} \(page.title): \(page.summary)\(show)\(here.line)"
                }
            let source = top.first { !$0.read && $0.part != nil }?.part.map { "- ability.read {\"id\":\"\($0)\"} How \($0) is made and what it reads" }
            let lines = reads + (source.map { [$0] } ?? []) + rooms
            TurnTraceBus.fireFromContext(kind: "context.parts", payload: .object(["lines": .array(lines.map(JSONValue.string))]), turn: turn)
            let parts = (named: inMind, ranked: ranking.actions.compactMap { $0.authored ? $0.id : nil })
            guard !lines.isEmpty else { return ("", parts) }
            return ("Parts of me this ask touches, and how to call them. Live state is read, not remembered: when my answer needs a fact "
                + "one of these holds, I run the read instead of offering to. A fact this context already gives, such as the local time, "
                + "what I know of the user or my recent life, needs no read.\n" + lines.joined(separator: "\n"), parts)
        } catch {
            TurnTraceBus.fireFromContext(kind: "context.parts.unavailable", payload: .object(["reason": .string(error.localizedDescription)]),
                turn: turn)
            return ("", ([], []))
        }
    }
}
