import MindCore
import DeskCore
import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ContextExpandRoute.swift` | Route exact context expansion under its held call |

enum ContextExpandRoute {
    struct Target: Sendable {
        let tool: String
        let input: [String: JSONValue]
        let locator: String
    }

    enum Translation: Sendable {
        case native
        case delegated(Target)
    }

    private enum Route: String, CaseIterable {
        case memory = "memory:"
        case result = "result:"
        case graph = "kg:"

        var destination: (tool: String, idKey: String, forwarded: [DoorFieldDescriptor]) {
            switch self {
            case .memory: ("recall_memory", "memory_id", [ContextExpandArgs.offsetField, ContextExpandArgs.maxCharactersField])
            case .result: ("tool_result_page", "result_handle", [ContextExpandArgs.pageField])
            case .graph: ("search_kg", "entity_id", [])
            }
        }
    }

    private static let declaredKeys = Set(ContextExpandArgs.doorFields.map(\.name))

    static func normalizeLocator(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["[context_expand ", "[context.expand "] where trimmed.hasPrefix(prefix) {
            var inner = String(trimmed.dropFirst(prefix.count))
            while inner.hasSuffix("]") { inner.removeLast() }
            return inner.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return trimmed
    }

    private static func delegatedRoute(for locator: String) -> Route? {
        Route.allCases.first { locator.hasPrefix($0.rawValue) }
    }

    static func delegatedActions(in args: [String: JSONValue]) throws -> [String] {
        var candidates: [String] = []
        func collect(_ value: JSONValue?) {
            switch value {
            case .string(let text)?: candidates.append(text)
            case .array(let items)?: candidates.append(contentsOf: items.compactMap(\.stringValue))
            default: break
            }
        }
        collect(args["atom_id"])
        guard let action = AppActions.action("context.expand", in: try AppActions.all) else {
            throw ToolFailureError("context.expand is unavailable in the action catalog.",
                effects: .none, code: "action_catalog_unavailable")
        }
        let schema = try AppActions.discovery(action).objectValue?["args_schema"]
        let bound = AppActions.boundArguments(action, args, schema: schema).args
        collect(bound["atom_id"])
        collect(AppToolExecutor.normalizedBoundArguments(action, bound, schema: schema, recordShims: false)["atom_id"])
        var targets: [String] = []
        for raw in candidates {
            guard let route = delegatedRoute(for: normalizeLocator(raw)) else { continue }
            let tool = route.destination.tool
            guard let target = ToolNameAliases.appAction(tool) else {
                throw ToolFailureError("The context.expand target \(tool) has no action in the catalog.",
                    effects: .none, code: "action_catalog_unavailable")
            }
            if !targets.contains(target) { targets.append(target) }
        }
        return targets
    }

    static func hasDelegatedPrefix(in input: [String: JSONValue]) -> Bool {
        guard let raw = input["atom_id"]?.stringValue else { return false }
        return delegatedRoute(for: normalizeLocator(raw)) != nil
    }

    private static func hasArgument(_ input: [String: JSONValue], _ key: String) -> Bool {
        guard let value = input[key] else { return false }
        return value != .null
    }

    static func translate(input: [String: JSONValue]) throws -> Translation {
        guard let rawAtomID = input["atom_id"]?.stringValue else { return .native }
        let locator = normalizeLocator(rawAtomID)
        guard let route = delegatedRoute(for: locator) else {
            if hasArgument(input, "page") {
                throw ToolFailureError("page applies only to result: handles, not offered atoms, history: or body:.",
                    argumentPath: "page", effects: .none, code: "bad_input", status: .refused,
                    instruction: "Use offset and max_characters (following next_offset) for atoms and history:, or omit page for body:.",
                    recovery: .correctArguments)
            }
            return .native
        }
        if let unknown = input.keys.sorted().first(where: { !$0.hasPrefix("__") && !declaredKeys.contains($0) }) {
            throw ToolFailureError("context.expand does not accept argument \(unknown).",
                argumentPath: unknown, effects: .none, code: "unknown_arg", status: .refused,
                instruction: "Remove \(unknown) and pass only supported context.expand arguments.", recovery: .correctArguments)
        }
        let id = String(locator.dropFirst(route.rawValue.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        switch route {
        case .memory:
            if hasArgument(input, "page") {
                throw ToolFailureError("memory: pages by character offset and max_characters, not page.",
                    argumentPath: "page", effects: .none, code: "bad_input", status: .refused,
                    instruction: "Omit page and use offset/max_characters (follow next_offset until null).", recovery: .correctArguments)
            }
            guard !id.isEmpty else {
                throw ToolFailureError("context.expand memory: needs a memory id.",
                    argumentPath: "atom_id", effects: .none, code: "bad_input", status: .refused,
                    instruction: "Pass memory:<id> for a memory record.", recovery: .correctArguments)
            }
        case .result:
            if hasArgument(input, "max_characters") {
                throw ToolFailureError("result: pages by section with page/next_page, not max_characters.",
                    argumentPath: "max_characters", effects: .none, code: "bad_input", status: .refused,
                    instruction: "Omit max_characters and use page (0-based section page, following next_page), or call result.page directly.",
                    recovery: .correctArguments)
            }
            if hasArgument(input, "offset") {
                throw ToolFailureError("result: pages by 0-based section page (page/next_page), not character offset.",
                    argumentPath: "offset", effects: .none, code: "bad_input", status: .refused,
                    instruction: "Pass page (default 0) and follow next_page instead of offset.", recovery: .correctArguments)
            }
            guard !id.isEmpty else {
                throw ToolFailureError("context.expand result: needs a result handle.",
                    argumentPath: "atom_id", effects: .none, code: "missing_result_handle", status: .refused,
                    instruction: "Copy result_handle from a retained bounded_tool_result response in this conversation.",
                    recovery: .correctArguments)
            }
        case .graph:
            for key in ["offset", "max_characters", "page"] where hasArgument(input, key) {
                throw ToolFailureError("kg: returns the entity's default neighborhood (up to 10 edges) and takes no paging arguments.",
                    argumentPath: key, effects: .none, code: "bad_input", status: .refused,
                    instruction: "Omit offset, max_characters and page when expanding kg:<entity id>, or call graph.search for custom limits.",
                    recovery: .correctArguments)
            }
            guard !id.isEmpty else {
                throw ToolFailureError("context.expand kg: needs an entity id.",
                    argumentPath: "atom_id", effects: .none, code: "bad_input", status: .refused,
                    instruction: "Pass kg:<entity id> for a knowledge-graph entity.", recovery: .correctArguments)
            }
        }
        let destination = route.destination
        let forwardedKeys = Set(destination.forwarded.map(\.name))
        var target = input.filter { $0.key.hasPrefix("__") }
        target[destination.idKey] = .string(id)
        for key in input.keys.sorted() where key != ContextExpandArgs.atomIDField.name && !key.hasPrefix("__") && hasArgument(input, key) {
            guard forwardedKeys.contains(key) else {
                throw ToolFailureError("\(route.rawValue) does not accept argument \(key).",
                    argumentPath: key, effects: .none, code: "bad_input", status: .refused,
                    instruction: "Omit \(key) for \(route.rawValue) locators.", recovery: .correctArguments)
            }
            target[key] = input[key]
        }
        return .delegated(Target(tool: destination.tool, input: target, locator: locator))
    }
}
