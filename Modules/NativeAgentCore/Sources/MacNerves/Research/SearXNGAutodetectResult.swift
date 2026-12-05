import Foundation
import PersistenceCore
// Blueprint: | `SearXNGAutodetectResult.swift` | SearXNG discovery outcome, gaps and presentation |

public enum SearXNGAutodetectOutcome: Equatable, Sendable {
    case found(String, gaps: [String])
    case notFound(String)
    case failed(String)
}

public struct SearXNGAutodetectResult: Sendable, Equatable {
    public var outcome: SearXNGAutodetectOutcome {
        guard found else {
            if !gaps.isEmpty { return .failed("Search discovery has unavailable candidates: " + gaps.joined(separator: "; ")) }
            let detail = error?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let detail, !detail.isEmpty {
                return .notFound(detail)
            }
            return .notFound("No reachable local instance was found.")
        }
        guard let baseURL = baseURL,
              !baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .failed("SearXNG detection returned no usable URL.")
        }
        do {
            let normalized = try SwiftNativeResearchClient.normalizedSearXNGBaseURL(baseURL)
            return .found(normalized, gaps: gaps)
        } catch {
            return .failed("SearXNG detection returned an invalid URL: \(error.localizedDescription)")
        }
    }

    public let found: Bool
    public let baseURL: String?
    public let source: String?     // "common-port" | "docker" | nil when none
    public let error: String?
    public let gaps: [String]

    public init(found: Bool, baseURL: String?, source: String?, error: String?, gaps: [String]) {
        self.found = found
        self.baseURL = baseURL
        self.source = source
        self.error = error
        self.gaps = gaps
    }

    public func toJSON() -> JSONValue {
        var obj: [String: JSONValue] = [:]
        obj["found"] = .bool(found)
        obj["baseURL"] = baseURL.map { .string($0) } ?? .null
        obj["source"] = source.map { .string($0) } ?? .null
        obj["error"] = error.map { .string($0) } ?? .null
        obj["gaps"] = .array(gaps.map { .string($0) })
        return .object(obj)
    }
}
