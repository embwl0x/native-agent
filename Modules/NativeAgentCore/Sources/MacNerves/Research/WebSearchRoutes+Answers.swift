import PersistenceCore
// Blueprint: | `WebSearchRoutes+Answers.swift` | What a web search and a web page read answer with |

package struct WebFindings: DoorAnswer {
    package struct Link: Codable, Sendable {
        package let title: String
        package let url: String
    }

    package struct Panel: Codable, Sendable {
        package let title: String
        package let summary: String?
        package let url: String?
    }

    package var results: [ResearchSearchResult]?
    package var text: String?
    package var links: [Link]?
    package var answers: [String]?
    package var infoboxes: [Panel]?
    package var route: String
    package var url: String?
    package var title: String?
    package var documentId: String?
    package var senseProvenance: String?
    package var access: JSONValue?
    package var message: String?
    package var notCovered: String?
    package var suggestions: [String]?
    package var corrections: [String]?
    package var gaps: [String]?
    package var unresponsiveEngines: [String]?
    package var elapsedMs: Int64
    package var tabClosed: Bool?
    package var tabLeftOpen: Int64?
    package var tabCloseError: String?

    init(_ response: ResearchSearchResponse, message: String?, elapsedMs: Int64) {
        func present<Value>(_ values: [Value]) -> [Value]? { values.isEmpty ? nil : values }
        results = response.results
        answers = present(response.answers)
        infoboxes = present(response.infoboxes.compactMap(\.objectValue).map {
            Panel(title: $0["title"]?.stringValue ?? "", summary: $0["summary"]?.stringValue, url: $0["url"]?.stringValue)
        })
        route = "searxng"
        self.message = message
        suggestions = present(response.suggestions)
        corrections = present(response.corrections)
        gaps = present(response.gaps)
        unresponsiveEngines = present(response.unresponsiveEngines)
        self.elapsedMs = elapsedMs
    }

    init(chromeText text: String?, links: JSONValue?, elapsedMs: Int64) {
        self.text = text
        self.links = JSONValue.objectArray(links).compactMap { link in
            guard let title = link["title"]?.stringValue, let url = link["url"]?.stringValue else { return nil }
            return Link(title: title, url: url)
        }
        route = "chrome"
        self.elapsedMs = elapsedMs
    }
}

package struct WebPageRead: DoorAnswer {
    package var text: String?
    package var sensePage: String?
    package var url: String
    package var title: String?
    package var createdAt: String?
    package var selection: JSONValue?
    package var coverage: JSONValue?
    package var sourceReceipt: JSONValue?
    package var receiptRetention: JSONValue?
    package var textReader: String?
    package var usedBrowser: Bool?
    package var readerNote: String?
    package var notCovered: String?
    package var next: JSONValue?
    package var page: JSONValue?
    package var httpRead: JSONValue?
    package var browserRead: JSONValue?
    package var tabLeftOpen: Int64?
    package var tabCloseError: String?
}
