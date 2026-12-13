import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `WebSearchRoutes.swift` | `WebSearchRoutes`: checked SearXNG results and setup failures |

public enum WebSearchRoutes {
    public static func search(
        searxng: @Sendable () async throws -> ResearchSearchResponse
    ) async -> JSONValue {
        let started = Date()
        func elapsed() -> JSONValue { .int(Int64(Date().timeIntervalSince(started) * 1000)) }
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
                    "agent": .string("web"), "untrusted_remote_data": .bool(true),
                    "message": .string("SearXNG's engines gave no sources: "
                        + response.unresponsiveEngines.joined(separator: "; ") + ". Run Doctor to check SearXNG.")])
            }
            guard case .object(var result) = response.toJSON() else {
                return failure("searxng_unreadable", "The search response was unreadable. Retry this search.")
            }
            result["route"] = .string("searxng")
            switch verdict {
            case .empty:
                result["message"] = .string("No results from SearXNG. Try other words.")
            case .incomplete where !response.hasContent:
                result["message"] = .string("No usable results. Search coverage is incomplete. Repair the reported SearXNG result fields.")
            default: break
            }
            result["elapsed_ms"] = elapsed()
            return .object(["status": .string("ok"), "result": .object(result)])
        } catch where Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
            return cancelled
        } catch ResearchClientError.notConfigured {
            return .object(["status": .string("failed"), "reason": .string("searxng_not_configured"), "route": .string("searxng"),
                "elapsed_ms": elapsed(),
                "message": .string("Web search failed. No search service is set: set Search service (research.search_url) to the SearXNG address, or to auto to find one running on this Mac, then search again."),
                "remedy": .object(["kind": .string("correct_route"), "instruction": .string("Set Search service, then search again."),
                    "next_call": .object(["tool": .string("app"), "input": .object(["action": .string("setting.set"),
                        "args": .object(["setting": .string("research.search_url"), "value": .string("auto")])])])])])
        } catch ResearchClientError.httpStatus(let status) {
            return .object(["status": .string("failed"), "reason": .string("http_status"), "route": .string("searxng"),
                "elapsed_ms": elapsed(), "http_status": .int(Int64(status)),
                "message": .string("SearXNG: " + ResearchClientError.httpStatus(status).localizedDescription)])
        } catch {
            return failure("searxng_failed", "SearXNG did not answer (\(error.localizedDescription)). Run Doctor to check SearXNG.")
        }
    }

}
