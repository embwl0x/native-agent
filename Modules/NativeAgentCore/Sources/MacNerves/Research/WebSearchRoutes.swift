import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `WebSearchRoutes.swift` | `WebSearchRoutes`: checked SearXNG results, or the results page Chrome read where no SearXNG is set, and what would work on a Mac with neither |

public enum WebSearchRoutes {
    public static func search(
        searxng: @Sendable () async throws -> ResearchSearchResponse
    ) async -> JSONValue {
        let started = Date()
        func milliseconds() -> Int64 { Int64(Date().timeIntervalSince(started) * 1000) }
        func elapsed() -> JSONValue { .int(milliseconds()) }
        func failure(_ reason: String, _ message: String) -> JSONValue {
            .object(["status": .string("failed"), "reason": .string(reason), "route": .string("searxng"),
                     "elapsed_ms": elapsed(), "message": .string("Web search failed. \(message)")])
        }
        let cancelled: JSONValue = .object(["status": .string("cancelled"), "reason": .string("cancelled"),
                                            "message": .string("Web search was cancelled.")])
        do {
            try Task.checkCancellation()
            let response = try await searxng()
            try Task.checkCancellation()
            let verdict = response.verdict
            if case .enginesFailed = verdict {
                return .object(["status": .string("failed"), "reason": .string("searxng_failed"),
                    "route": .string("searxng"), "elapsed_ms": elapsed(), "result": response.toJSON(),
                    "message": .string("SearXNG's engines gave no sources: "
                        + response.unresponsiveEngines.joined(separator: "; ") + ". Run Doctor to check SearXNG.")])
            }
            let message: String? = switch verdict {
            case .empty: "No results from SearXNG. Try other words."
            case .incomplete where !response.hasContent:
                "No usable results. Search coverage is incomplete. Repair the reported SearXNG result fields."
            default: nil
            }
            return try WebFindings(response, message: message, elapsedMs: milliseconds()).answer(status: "ok")
        } catch where Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
            return cancelled
        } catch ResearchClientError.httpStatus(let status) {
            return .object(["status": .string("failed"), "reason": .string("http_status"), "route": .string("searxng"),
                "elapsed_ms": elapsed(), "http_status": .int(Int64(status)),
                "message": .string("SearXNG: " + ResearchClientError.httpStatus(status).localizedDescription)])
        } catch {
            return failure("searxng_failed", "SearXNG did not answer (\(error.localizedDescription)). Run Doctor to check SearXNG.")
        }
    }

    package static func unavailable(since started: Date) throws -> JSONValue {
        let app = MacApplications.defaultBrowser
        var found = WebFindings(chromeText: nil, links: nil, elapsedMs: Int64(Date().timeIntervalSince(started) * 1000))
        found.route = "none"
        found.message = app.map {
            "No search service or Chrome on this Mac. Use mac.act in \($0) to search from a new tab’s address bar, then mac.look."
        } ?? "I couldn't identify a default browser. Use mac.look to find an open browser or web.read with a known address."
        return try found.answer(status: "failed", ["reason": .string("no_search_route"), "effects": .string("none"),
            "remedy": .object(["kind": .string("correct_route"), "next_call": BrowserConnectionMirror.windowRead(app: app)])])
    }

    public static func chrome(_ arrived: [String: JSONValue], left: [String], elapsedMs: Int64) throws -> JSONValue {
        let page = arrived["page"]?.objectValue ?? [:]
        let text = page["text"]?.nonemptyString
        var found = WebFindings(chromeText: text, links: arrived["links"], elapsedMs: elapsedMs)
        found.url = (page["url"] ?? arrived["url"])?.stringValue
        found.title = (page["title"] ?? arrived["title"])?.stringValue
        found.documentId = page["document_id"]?.stringValue
        found.senseProvenance = page["sense_provenance"]?.stringValue
        found.tabClosed = arrived["tab_closed"]?.boolValue
        found.tabLeftOpen = arrived["tab_left_open"]?.strictInt64
        found.tabCloseError = arrived["tab_close_error"]?.stringValue
        if !left.isEmpty { found.notCovered = "Chrome did not apply " + left.joined(separator: " or ") + "." }
        let gaps = JSONValue.stringArray(page["gaps"])
        if !gaps.isEmpty { found.gaps = gaps }
        if let access = page["access"]?.objectValue {
            found.access = .object(access)
            found.message = page["error"]?.stringValue
            return try found.answer(status: "blocked", ["reason": access["kind"] ?? .string("access_required")])
        }
        let failure = arrived["page_error"]?.objectValue ?? arrived["error"]?.objectValue ?? [:]
        let failureCode = failure["failure_code"] ?? failure["code"] ?? arrived["failure_code"]
        let reason = page["reason"] ?? failureCode ?? arrived["reason"]
        if page["status"] == .string("completed"), text != nil, gaps.isEmpty { return try found.answer(status: "ok") }
        var verdict: [String: JSONValue] = [:]
        verdict["remedy"] = page["remedy"] ?? failure["remedy"] ?? arrived["remedy"]
        if !page.isEmpty || arrived["outcome"] == .string("succeeded") {
            verdict["reason"] = reason ?? .string("incomplete_read")
            if gaps.isEmpty { found.message = "I couldn’t read the whole results page." }
            return try found.answer(status: "partial", verdict)
        }
        verdict["reason"] = reason ?? .string("search_unavailable")
        verdict["effects"] = arrived["effects"]
        found.message = failure["message"]?.nonemptyString ?? ChatToolOutcome.explanation(.object(arrived)) ?? "I couldn’t open the results page."
        return try found.answer(status: "failed", verdict)
    }
}
