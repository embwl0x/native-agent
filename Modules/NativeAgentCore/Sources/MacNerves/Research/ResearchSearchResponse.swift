import Foundation
import PersistenceCore
// Blueprint: | `ResearchSearchResponse.swift` | Checked search envelope, result gaps and engine failures |

public struct ResearchSearchResponse: Sendable, Equatable {
    public let results: [ResearchSearchResult]
    public let unresponsiveEngines: [String]
    public let gaps: [String]
    public let answers: [String]
    public let infoboxes: [JSONValue]
    public let suggestions: [String]
    public let corrections: [String]

    public init(results: [ResearchSearchResult], unresponsiveEngines: [String] = [], gaps: [String] = [],
                answers: [String] = [], infoboxes: [JSONValue] = [], suggestions: [String] = [], corrections: [String] = []) {
        self.results = results
        self.unresponsiveEngines = unresponsiveEngines
        self.gaps = gaps
        self.answers = answers
        self.infoboxes = infoboxes
        self.suggestions = suggestions
        self.corrections = corrections
    }

    public var hasContent: Bool { !results.isEmpty || !answers.isEmpty || !infoboxes.isEmpty }

    enum Verdict {
        case answered, empty, enginesFailed, incomplete
    }

    var verdict: Verdict {
        if !hasContent && !unresponsiveEngines.isEmpty { return .enginesFailed }
        if results.isEmpty && !gaps.isEmpty { return .incomplete }
        return hasContent ? .answered : .empty
    }

    init(data: Data) throws {
        let parsed: JSONValue
        do { parsed = try JSONValue.parse(data) }
        catch { throw ResearchClientError.malformedResponse("SearXNG body is not JSON: \(error)") }
        guard case .object(let payload) = parsed else { throw ResearchClientError.malformedResponse("SearXNG body is not a JSON object") }
        guard case .array(let items)? = payload["results"] else { throw ResearchClientError.malformedResponse("SearXNG results is missing or is not an array") }
        var gaps: [String] = []
        let results = try Self.interleavedResults(items, gaps: &gaps)

        let engines: [JSONValue]
        switch payload["unresponsive_engines"] {
        case .array(let values)?: engines = values
        default: throw ResearchClientError.malformedResponse("SearXNG unresponsive_engines must be an array")
        }
        var failures: [String] = []
        for (index, value) in engines.enumerated() {
            try Task.checkCancellation()
            guard case .array(let pair) = value, pair.count == 2,
                  case .string(let name) = pair[0], !name.isEmpty,
                  case .string(let reason) = pair[1] else {
                gaps.append("SearXNG unresponsive_engines[\(index)] must contain an engine name and reason")
                continue
            }
            failures.append(name + ": " + reason)
        }
        func supplementalValues(_ key: String) -> [JSONValue] {
            guard let field = payload[key] else { return [] }
            guard case .array(let values) = field else {
                gaps.append("SearXNG \(key) must be an array when present")
                return []
            }
            return values
        }
        var answers: [String] = []
        for (index, value) in supplementalValues("answers").enumerated() {
            try Task.checkCancellation()
            let answer: String? = switch value {
            case .string(let text): text
            case .object(let fields): fields["answer"]?.stringValue
            default: nil
            }
            guard let answer, !answer.isEmpty else {
                gaps.append("SearXNG answers[\(index)] must contain answer text")
                continue
            }
            answers.append(answer)
        }
        var infoboxes: [JSONValue] = []
        for (index, value) in supplementalValues("infoboxes").enumerated() {
            try Task.checkCancellation()
            guard case .object(let box) = value, case .string(let title)? = box["infobox"], !title.isEmpty else {
                gaps.append("SearXNG infoboxes[\(index)] must contain a title")
                continue
            }
            var panel: [String: JSONValue] = ["title": .string(title)]
            switch box["content"] {
            case .string(let summary)? where !summary.isEmpty: panel["summary"] = .string(String(summary.prefix(800)))
            case nil, .string?: break
            default: gaps.append("SearXNG infoboxes[\(index)].content must be a string")
            }
            switch box["urls"] {
            case .array(let urls)?:
                for (urlIndex, item) in urls.enumerated() {
                    try Task.checkCancellation()
                    guard let url = item.objectValue?["url"]?.stringValue else {
                        gaps.append("SearXNG infoboxes[\(index)].urls[\(urlIndex)] must contain a URL string")
                        continue
                    }
                    if panel["url"] == nil { panel["url"] = .string(url) }
                }
            case nil: break
            default: gaps.append("SearXNG infoboxes[\(index)].urls must be an array")
            }
            infoboxes.append(.object(panel))
        }
        func hints(_ key: String) -> [String] {
            guard case .array(let values)? = payload[key] else { return [] }
            var hints: [String] = []
            for case .string(let raw) in values {
                let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { hints.append(String(text.prefix(200))) }
                if hints.count == 5 { break }
            }
            return hints
        }
        self.init(results: results, unresponsiveEngines: failures, gaps: gaps, answers: answers, infoboxes: Array(infoboxes.prefix(3)),
                  suggestions: hints("suggestions"), corrections: hints("corrections"))
    }

    private static func interleavedResults(_ items: [JSONValue], gaps: inout [String]) throws -> [ResearchSearchResult] {
        var laneIndex: [String: Int] = [:]
        var lanes: [[ResearchSearchResult]] = []
        for (index, item) in items.enumerated() {
            try Task.checkCancellation()
            do {
                guard case .object(let entry) = item else { throw ResearchClientError.malformedResponse("SearXNG results[\(index)] is not an object") }
                func string(_ key: String) throws -> String {
                    guard case .string(let value)? = entry[key] else {
                        throw ResearchClientError.malformedResponse("SearXNG results[\(index)].\(key) must be a string")
                    }
                    return value
                }
                func optionalString(_ key: String) throws -> String? {
                    guard let value = entry[key], value != .null else { return nil }
                    return try string(key)
                }
                let title = try string("title"), url = try string("url"), content = try optionalString("content") ?? ""
                guard let link = URLComponents(string: url), let scheme = link.scheme, !scheme.isEmpty,
                      link.url != nil,
                      !["http", "https"].contains(scheme.lowercased()) || link.host?.isEmpty == false,
                      !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw ResearchClientError.malformedResponse("SearXNG results[\(index)].url must be an absolute URL")
                }
                var source: String?
                switch entry["engines"] {
                case .array(let engines)?:
                    let names = try engines.enumerated().map { engineIndex, engine -> String in
                        guard case .string(let name) = engine, !name.isEmpty else {
                            throw ResearchClientError.malformedResponse("SearXNG results[\(index)].engines[\(engineIndex)] must be an engine name")
                        }
                        return name
                    }
                    source = names.isEmpty ? nil : names.joined(separator: ",")
                case nil: source = nil
                default: throw ResearchClientError.malformedResponse("SearXNG results[\(index)].engines must be an array when present")
                }
                if let engine = entry["engine"] {
                    guard case .string(let name) = engine else {
                        throw ResearchClientError.malformedResponse("SearXNG results[\(index)].engine must be a string when present")
                    }
                    if source == nil && !name.isEmpty { source = name }
                }
                let date: String?
                do { date = try optionalString("publishedDate") }
                catch { gaps.append(error.localizedDescription); date = nil }
                let engine = source?.split(separator: ",", maxSplits: 1).first.map(String.init) ?? ""
                let lane = laneIndex[engine] ?? lanes.count
                if lane == lanes.count {
                    laneIndex[engine] = lane
                    lanes.append([])
                }
                lanes[lane].append(ResearchSearchResult(title: title, url: url, snippet: content, source: source, publishedDate: date))
            } catch let error as ResearchClientError {
                gaps.append(error.localizedDescription)
            }
        }
        var results: [ResearchSearchResult] = []
        var active = Array(lanes.indices)
        var round = 0
        while !active.isEmpty {
            try Task.checkCancellation()
            for index in active { results.append(lanes[index][round]) }
            round += 1
            active.removeAll { lanes[$0].count == round }
        }
        return results
    }

    public func toJSON() -> JSONValue {
        var obj: [String: JSONValue] = ["results": .array(results.map { $0.toJSON() })]
        obj["gaps"] = .array(gaps.map(JSONValue.string))
        if !answers.isEmpty { obj["answers"] = .array(answers.map(JSONValue.string)) }
        if !infoboxes.isEmpty { obj["infoboxes"] = .array(infoboxes) }
        if !suggestions.isEmpty { obj["suggestions"] = .array(suggestions.map(JSONValue.string)) }
        if !corrections.isEmpty { obj["corrections"] = .array(corrections.map(JSONValue.string)) }
        if !unresponsiveEngines.isEmpty {
            obj["unresponsive_engines"] = .array(unresponsiveEngines.map(JSONValue.string))
        }
        return .object(obj)
    }
}
