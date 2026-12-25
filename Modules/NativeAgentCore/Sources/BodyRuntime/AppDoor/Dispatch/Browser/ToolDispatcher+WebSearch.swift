import Foundation
import DeskCore
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ToolDispatcher+WebSearch.swift` | One web search: through SearXNG where an address is set, else a Chrome tab of the agent's own, or a handoff to Mac controls on a Mac with no Chrome |

extension ToolDispatcher {
    func dispatchWebSearch(turn: Turn, invocation: ChatToolInvocation, args: WebSearchArgs) async throws -> JSONValue {
        let query = args.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            throw ToolFailureError("search needs query: the words to search for.", argumentPath: "query", effects: .none)
        }
        let categories = args.categories.trimmedNonEmpty, reader = pageReader
        guard try ResearchClient.checkedSearxngBaseURL(root: dataRoot).trimmedNonEmpty != nil else {
            try Task.checkCancellation()
            return try await searchInChrome(query, left: [categories.map { _ in "categories" }, args.timeRange.map { _ in "time_range" }].compactMap { $0 },
                                            turn: turn, invocation: invocation)
        }
        var result = await WebSearchRoutes.search {
            try await reader.search(query: query, categories: categories, timeRange: args.timeRange)
        }
        let reply = ToolResult(result)
        if case .object(var fields) = result,
           !(reply.said("ok") && reply.status == fields["status"]?.stringValue) {
            fields["effects"] = .string("none")
            result = .object(fields)
        }
        return result
    }

    private func searchInChrome(_ query: String, left: [String], turn: Turn, invocation: ChatToolInvocation) async throws -> JSONValue {
        let started = Date()
        guard BrowserConnectionMirror.usesChrome else { return try WebSearchRoutes.unavailable(since: started) }
        let arrived: JSONValue
        if let door = invocation.appDoor {
            do {
                arrived = try await door.perform("browser.chrome_navigate", ["__search": .string(query), "new_tab": .bool(true)], turn,
                    invocation.with(\.frameSource, "direct").with(\.readOccasion, "web.search"))
            } catch is CancellationError { throw CancellationError() }
            catch {
                try Task.checkCancellation()
                arrived = ChatToolOutcome.failure(error: error, tool: "chrome.navigate")
            }
        } else { arrived = .object(["message": .string("this call has no way to Chrome.")]) }
        return try WebSearchRoutes.chrome(arrived.objectValue ?? [:], left: left, elapsedMs: Int64(Date().timeIntervalSince(started) * 1000))
    }
}
