import MindCore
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

    private static let allowedKeys: Set<String> = ["atom_id", "offset", "max_characters", "page"]

    static func normalizeLocator(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["[context_expand ", "[context.expand "] where trimmed.hasPrefix(prefix) {
            var inner = String(trimmed.dropFirst(prefix.count))
            while inner.hasSuffix("]") { inner.removeLast() }
            return inner.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return trimmed
    }

    static func delegatedAction(for raw: String) -> String? {
        let locator = normalizeLocator(raw)
        if locator.hasPrefix("memory:") { return "memory.recall" }
        if locator.hasPrefix("result:") { return "result.page" }
        if locator.hasPrefix("kg:") { return "graph.search" }
        return nil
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
            if let target = delegatedAction(for: raw), !targets.contains(target) { targets.append(target) }
        }
        return targets
    }

    static func hasDelegatedPrefix(in input: [String: JSONValue]) -> Bool {
        guard let raw = input["atom_id"]?.stringValue else { return false }
        return delegatedAction(for: raw) != nil
    }

    private static func hasArgument(_ input: [String: JSONValue], _ key: String) -> Bool {
        guard let value = input[key] else { return false }
        return value != .null
    }

    static func translate(input: [String: JSONValue]) throws -> Translation {
        guard let rawAtomID = input["atom_id"]?.stringValue else { return .native }
        let locator = normalizeLocator(rawAtomID)
        let isMemory = locator.hasPrefix("memory:")
        let isResult = locator.hasPrefix("result:")
        let isKG = locator.hasPrefix("kg:")
        guard isMemory || isResult || isKG else {
            if hasArgument(input, "page") {
                throw ToolFailureError("page applies only to result: handles, not offered atoms, history: or body:.",
                    argumentPath: "page", effects: .none, code: "bad_input", status: .refused,
                    instruction: "Use offset and max_characters (following next_offset) for atoms and history:, or omit page for body:.",
                    recovery: .correctArguments)
            }
            return .native
        }
        if let unknown = input.keys.sorted().first(where: { !$0.hasPrefix("__") && !allowedKeys.contains($0) }) {
            throw ToolFailureError("context.expand does not accept argument \(unknown).",
                argumentPath: unknown, effects: .none, code: "unknown_arg", status: .refused,
                instruction: "Remove \(unknown) and pass only supported context.expand arguments.", recovery: .correctArguments)
        }
        let transport = input.filter { $0.key.hasPrefix("__") }
        if isMemory {
            if hasArgument(input, "page") {
                throw ToolFailureError("memory: pages by character offset and max_characters, not page.",
                    argumentPath: "page", effects: .none, code: "bad_input", status: .refused,
                    instruction: "Omit page and use offset/max_characters (follow next_offset until null).", recovery: .correctArguments)
            }
            let id = String(locator.dropFirst("memory:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty else {
                throw ToolFailureError("context.expand memory: needs a memory id.",
                    argumentPath: "atom_id", effects: .none, code: "bad_input", status: .refused,
                    instruction: "Pass memory:<id> for a memory record.", recovery: .correctArguments)
            }
            var target = transport
            target["memory_id"] = .string(id)
            if hasArgument(input, "offset"), let offset = input["offset"] { target["offset"] = offset }
            if hasArgument(input, "max_characters"), let maxChars = input["max_characters"] { target["max_characters"] = maxChars }
            return .delegated(Target(tool: "recall_memory", input: target, locator: locator))
        }
        if isResult {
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
            let handle = String(locator.dropFirst("result:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !handle.isEmpty else {
                throw ToolFailureError("context.expand result: needs a result handle.",
                    argumentPath: "atom_id", effects: .none, code: "missing_result_handle", status: .refused,
                    instruction: "Copy result_handle from a retained bounded_tool_result response in this conversation.",
                    recovery: .correctArguments)
            }
            var target = transport
            target["result_handle"] = .string(handle)
            if hasArgument(input, "page"), let page = input["page"] { target["page"] = page }
            return .delegated(Target(tool: "tool_result_page", input: target, locator: locator))
        }
        for key in ["offset", "max_characters", "page"] where hasArgument(input, key) {
            throw ToolFailureError("kg: returns the entity's default neighborhood (up to 10 edges) and takes no paging arguments.",
                argumentPath: key, effects: .none, code: "bad_input", status: .refused,
                instruction: "Omit offset, max_characters and page when expanding kg:<entity id>, or call graph.search for custom limits.",
                recovery: .correctArguments)
        }
        let entityID = String(locator.dropFirst("kg:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !entityID.isEmpty else {
            throw ToolFailureError("context.expand kg: needs an entity id.",
                argumentPath: "atom_id", effects: .none, code: "bad_input", status: .refused,
                instruction: "Pass kg:<entity id> for a knowledge-graph entity.", recovery: .correctArguments)
        }
        var target = transport
        target["entity_id"] = .string(entityID)
        return .delegated(Target(tool: "search_kg", input: target, locator: locator))
    }
}
