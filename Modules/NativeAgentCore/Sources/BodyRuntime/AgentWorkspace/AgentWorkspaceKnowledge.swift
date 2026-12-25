import Foundation
import PersistenceCore
import MacNerves
// Blueprint: | `AgentWorkspaceKnowledge.swift` | `AgentWorkspaceKnowledge`: memory/web reads and existing app memory actions |

enum AgentWorkspaceKnowledge {
    static let destinations: [AgentWorkspaceDestination] = [
        .init(id: "memory", title: "Memory", summary: "Recall something, inspect its evidence, or record a memory.",
              tool: "recall_memory", searchField: "query", tools: ["recall_memory", "commit_memory"], searchLabel: "Recall something"),
        .init(id: "research", title: "Research", summary: "Search the web, read a source, or investigate in the browser.",
              tool: nil, tools: ["read_page", "browser.chrome_navigate"]),
    ]

    static let webSearchTool = "web_search"

    static let readTools: Set<String> = ["recall_memory", "read_page", webSearchTool]

    static func project(tool: String, input: [String: JSONValue], result: JSONValue) -> WorkspacePage? {
        switch tool {
        case webSearchTool: return webSearch(input: input, result: result)
        case "recall_memory": return memory(input: input, result: result)
        case "read_page":
            var actions: [AgentWorkspaceButton] = [
                .init(label: "Search the web", action: .searchWeb, needsText: true),
                .init(label: "Read another web page", action: .perform(tool: "read_page", input: [:], title: "Web source", textField: "url", isEffect: false),
                    needsText: true),
            ]
            if let url = validWebURL(input["url"]) {
                actions.append(AgentWorkspaceApps.website(url))
            }
            return .init(title: "Web source", content: result, items: [], actions: actions)
        default: return nil
        }
    }

    private static func webSearch(input: [String: JSONValue], result: JSONValue) -> WorkspacePage {
        let reply = ToolResult(result)
        var content = result.objectValue ?? [:]
        var inner = (content.removeValue(forKey: "result") ?? .null).objectValue ?? [:]
        let inChrome = content["route"] == .string("chrome")
        let returnedRows = inner.removeValue(forKey: "results") ?? content.removeValue(forKey: inChrome ? "links" : "results")
        let rows: [JSONValue] = if case .array(let list)? = returnedRows { list } else { [] }
        content.merge(inner) { old, _ in old }
        var gaps: [JSONValue] = if case .array(let values)? = content["gaps"] { values } else { [] }
        let items = rows.enumerated().compactMap { index, value -> AgentWorkspaceItem? in
            let row = value.objectValue ?? [:]
            guard let url = validWebURL(row["url"]) else {
                gaps.append(.string("results[\(index)].url: this home reader requires an HTTP or HTTPS URL without credentials."))
                return nil
            }
            let title = row["title"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } ?? url
            let site = URL(string: url)?.host?.replacingOccurrences(of: #"^www\."#, with: "", options: .regularExpression) ?? url
            let snippet = row["snippet"]?.stringValue?.replacingOccurrences(of: #"\s*(…|\.\.\.)?\s*Read more$"#, with: "…", options: .regularExpression)
            var details: [String: JSONValue] = ["site": .string(site), "snippet": snippet.map(JSONValue.string) ?? .null]
            details["date"] = row["published_date"]
            return .init(title: String(title.prefix(200)), content: .object(details),
                actions: [
                .init(label: "Read this page", action: .open(.record(tool: "read_page", input: ["url": .string(url)], title: String(title.prefix(100))))),
                AgentWorkspaceApps.website(url),
            ])
        }
        content["gaps"] = .array(gaps)
        let failed = reply.carriesFailureEvidence
        if !failed, content["status"] == nil || content["status"] == .string("ok") {
            content["status"] = .string("ok")
            let engines: [JSONValue] = if case .array(let values)? = content["unresponsive_engines"] { values } else { [] }
            if !gaps.isEmpty {
                content["message"] = .string(items.isEmpty
                    ? "No usable results; the named gaps do not establish no matches. Repair the reported search reads."
                    : "Readable results returned with named gaps. Repair the reported search reads.")
            } else if !inChrome, returnedRows == .array([]), engines.isEmpty, content["message"] == nil {
                content["message"] = .string("No results. Try other words.")
            }
            if let query = input["query"]?.stringValue { content["about"] = .string(inChrome
                ? "Search for \"\(query.prefix(80))\" in Chrome, in a tab of my own." : "Private search for \"\(query.prefix(80))\"; no browser tab was opened.") }
        }
        return .init(title: "Web search", content: .object(content), items: items, actions: [
            .init(label: "Search again", action: .perform(tool: webSearchTool, input: [:], title: "Web search", textField: "query", isEffect: false),
                needsText: true),
        ])
    }

    private static func memory(input: [String: JSONValue], result: JSONValue) -> WorkspacePage {
        var content = result.objectValue ?? [:]
        var items: [AgentWorkspaceItem] = []
        var actions: [AgentWorkspaceButton] = [
            .init(label: "Recall something else", action: .perform(tool: "recall_memory", input: [:], title: "Memory", textField: "query", isEffect: false),
                needsText: true),
            .init(label: "Record a memory", action: .open(.record(tool: "app", input: ["find": .string("commit_memory"), "args": .object([:])], title: "Record a memory"))),
        ]
        if case .array(let hits)? = content.removeValue(forKey: "hits") {
            items = hits.map { hit in
                let row = hit.objectValue ?? [:]
                var buttons: [AgentWorkspaceButton] = []
                if let id = identifier(row["id"]) {
                    buttons.append(.init(label: "Read memory and evidence", action: .open(.record(
                        tool: "recall_memory", input: ["memory_id": .string(id), "offset": .int(0), "max_characters": .int(2000)], title: memoryTitle(row)))))
                }
                return .init(title: String((row["preview"]?.stringValue ?? row["text"]?.stringValue ?? "Memory").prefix(100)), content: hit,
                    actions: buttons)
            }
            content["returned_memories"] = .int(Int64(hits.count))
            if content["has_more"] == .bool(true), let query = input["query"]?.stringValue,
               let after = furtherArguments(content["read_more"])?["after"] {
                var next = input
                next["query"] = .string(query)
                next["after"] = after
                actions.insert(.init(label: "More memories", action: .open(.record(
                    tool: "recall_memory", input: next, title: "Memory"))), at: 0)
            }
        }
        if let id = identifier(input["memory_id"]), content["id"] == .string(id) {
            if let continuation = memoryContinuation(content["read_more"], id: id, page: content) {
                actions.insert(.init(label: "Read next part", action: .open(.record(tool: "recall_memory", input: continuation, title: memoryTitle(content)))),
                    at: 0)
            } else if content["status"] == .string("record_changed") {
                actions.insert(.init(label: "Reopen changed memory", action: .open(.record(tool: "recall_memory", input: ["memory_id": .string(id), "offset"
                    : .int(0), "max_characters": .int(2000)], title: "Memory evidence"))), at: 0)
            }
        }
        return .init(title: "Memory", content: content.isEmpty ? result : .object(content), items: items, actions: actions)
    }

    static func memoryTitle(_ row: [String: JSONValue]) -> String {
        let excerpt = row["preview"]?.stringValue ?? row["text"]?.stringValue ?? row["content"]?.stringValue ?? ""
        let label = excerpt.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return label.isEmpty ? "Memory evidence" : "Memory: " + String(label.prefix(100))
    }

    private static func furtherArguments(_ call: JSONValue?) -> [String: JSONValue]? {
        guard let input = call?.objectValue?["input"]?.objectValue, input["action"] == .string("memory.recall") else { return nil }
        return input["args"]?.objectValue
    }

    private static func memoryContinuation(_ value: JSONValue?, id: String, page: [String: JSONValue]) -> [String: JSONValue]? {
        guard let next = furtherArguments(value),
              Set(next.keys).isSubset(of: ["memory_id", "offset", "max_characters", "expected_content_sha256"]),
              next["memory_id"] == .string(id), page["status"] == .string("ok"),
              case .int(let offset)? = next["offset"], offset > 0,
              next["offset"] == page["next_offset"],
              case .int(let size)? = next["max_characters"], size > 0, size <= 2000,
              let hash = next["expected_content_sha256"]?.stringValue, hash.count == 64,
              hash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              page["content_sha256"] == .string(hash) else { return nil }
        return next
    }


    private static func identifier(_ value: JSONValue?) -> String? {
        guard let value = value?.stringValue, !value.isEmpty, value.count <= 500,
              !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
        return value
    }
    private static func validWebURL(_ value: JSONValue?) -> String? {
        guard let value = value?.stringValue, value.count <= 8192 else { return nil }
        return webAddress(value)
    }

    static func webAddress(_ value: String) -> String? {
        guard let url = URL(string: value),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              url.host?.isEmpty == false, url.user == nil, url.password == nil else { return nil }
        return value
    }
}
