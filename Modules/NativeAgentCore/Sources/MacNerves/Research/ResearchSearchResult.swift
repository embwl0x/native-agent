import PersistenceCore
// Blueprint: | `ResearchSearchResult.swift` | Checked search result and JSON projection |

public struct ResearchSearchResult: Identifiable, Sendable, Hashable, Codable {
    public var id: String { url }
    public let title: String
    public let url: String
    public let snippet: String
    public let source: String?
    public let publishedDate: String?

    public init(title: String, url: String, snippet: String, source: String?, publishedDate: String? = nil) {
        self.title = title
        self.url = url
        self.snippet = snippet
        self.source = source
        self.publishedDate = publishedDate
    }

    public func toJSON() -> JSONValue {
        var obj: [String: JSONValue] = [:]
        obj["title"] = .string(title)
        obj["url"] = .string(url)
        obj["snippet"] = .string(snippet)
        obj["published_date"] = publishedDate.map(JSONValue.string)
        obj["source"] = source.map { .string($0) } ?? .null
        return .object(obj)
    }
}
