import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `FirstPartyModelDiscovery+Contracts.swift` | Exact first-party model descriptors, date normalization and sibling rules |

extension FirstPartyModelDiscovery {
    static func undated(_ id: String) -> String? {
        let tokens = id.split(separator: "-").map(String.init)
        func digits(_ token: String, _ count: Int) -> Bool { token.count == count && token.allSatisfy(\.isNumber) }
        if tokens.count > 1, digits(tokens[tokens.count - 1], 8) { return tokens.dropLast().joined(separator: "-") }
        if tokens.count > 3, digits(tokens[tokens.count - 3], 4), digits(tokens[tokens.count - 2], 2), digits(tokens[tokens.count - 1], 2) {
            return tokens.dropLast(3).joined(separator: "-")
        }
        return nil
    }

    struct StatedModel: Sendable, Equatable {
        var id: String
        var name: String?
        var line: String?
        var contextLength: Int?
        var maxOutputTokens: Int?
        var efforts: [String]?
        var defaultEffort: String?
        var adaptiveThinking: Bool?
        var vision: Bool?

        init(id: String) { self.id = id }

        init?(json: [String: JSONValue]) {
            guard let id = json["id"]?.stringValue, !id.isEmpty else { return nil }
            self.id = id
            name = json["name"]?.stringValue
            line = json["line"]?.stringValue
            contextLength = json["context_length"]?.exactIntegerValue
            maxOutputTokens = json["max_output_tokens"]?.exactIntegerValue
            efforts = json["reasoning_efforts"]?.arrayValue?.compactMap(\.stringValue)
            defaultEffort = json["default_reasoning_effort"]?.stringValue
            adaptiveThinking = json["adaptive_thinking"]?.boolValue
            vision = json["supports_vision"]?.boolValue
        }

        var json: [String: JSONValue] {
            var object: [String: JSONValue] = ["id": .string(id)]
            object["name"] = name.map(JSONValue.string)
            object["line"] = line.map(JSONValue.string)
            object["context_length"] = contextLength.map { JSONValue.int(Int64($0)) }
            object["max_output_tokens"] = maxOutputTokens.map { JSONValue.int(Int64($0)) }
            object["reasoning_efforts"] = efforts.map { JSONValue.array($0.map(JSONValue.string)) }
            object["default_reasoning_effort"] = defaultEffort.map(JSONValue.string)
            object["adaptive_thinking"] = adaptiveThinking.map(JSONValue.bool)
            object["supports_vision"] = vision.map(JSONValue.bool)
            return object
        }
    }

    /// One effective contract. A shipped row of the same model (whichever spelling the provider listed) gives every control; each limit comes from
    /// whichever of the row and the provider states it, the tighter when both do. Otherwise each field from what the provider stated, then the
    /// nearest shipped sibling, then minimal controls. A window neither states stays 0: unknown, and such a model is not offered.
    static func resolve(_ stated: StatedModel, route: String) -> FirstPartyModelDescriptor {
        let shipped = FirstPartyModelCatalog.models(forProviderID: route)
        let id = stated.id.lowercased()
        if let row = shipped.first(where: { $0.id.lowercased() == id }) ?? shipped.first(where: { sameModel($0.id, id) }) {
            return row.withLimits(id: stated.id, contextLength: stated.contextLength, maxOutputTokens: stated.maxOutputTokens)
        }
        let sibling = nearestSibling(of: stated.id, line: stated.line, route: route)
        let vocabulary: Set<String> = ["none", "minimal", "low", "medium", "high", "xhigh", "max"]
        var efforts = stated.efforts.map { $0.filter(vocabulary.contains) } ?? sibling?.supportedReasoningEfforts ?? []
        var defaultEffort = stated.defaultEffort ?? sibling?.defaultReasoningEffort ?? "default"
        if !efforts.contains(defaultEffort) {
            defaultEffort = "default"
            if !efforts.contains("default") { efforts.append("default") }
        }
        let provider = providerName(route)
        let note: String
        if let sibling {
            note = "New from \(provider). Its controls follow \(sibling.name) until this build knows it."
        } else if stated.efforts?.isEmpty == false {
            note = "New from \(provider). It offers the Think levels \(provider) lists, without Fast, until this build knows it."
        } else {
            note = "New from \(provider). It runs with the provider's defaults until this build knows it."
        }
        return FirstPartyModelDescriptor(
            id: stated.id,
            name: stated.name ?? displayName(stated.id),
            contextLength: stated.contextLength ?? sibling?.contextLength ?? 0,
            supportsVision: stated.vision ?? sibling?.supportsVision ?? false,
            supportsJSONMode: sibling?.supportsJSONMode ?? false,
            defaultReasoningEffort: defaultEffort,
            supportedReasoningEfforts: efforts,
            supportsFast: sibling?.supportsFast ?? false,
            supportsMidConversationSystem: sibling?.supportsMidConversationSystem ?? false,
            adaptiveThinking: stated.adaptiveThinking ?? sibling?.adaptiveThinking ?? false,
            usesResponses: route == "openai" && servesThroughResponses(stated.id),
            reasoningWire: sibling?.reasoningWire ?? .effort,
            maxOutputTokens: stated.maxOutputTokens,
            controlsNote: shipped.isEmpty ? nil : note)
    }

    /// A GPT-5-or-later model this build does not ship goes through Responses; older ones and `chat-latest` through Chat Completions.
    private static func servesThroughResponses(_ id: String) -> Bool {
        let tokens = id.lowercased().split(separator: "-").map(String.init)
        guard tokens.count >= 2, tokens[0] == "gpt", let major = dotted(tokens[1])?.first else { return false }
        return major >= 5
    }

    private struct Family: Equatable {
        let key: String
        let version: [Int]
    }

    static func nearestSibling(of id: String, line: String? = nil, route: String) -> FirstPartyModelDescriptor? {
        let shipped = FirstPartyModelCatalog.models(forProviderID: route)
        let id = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if route == "moonshot", let exact = shipped.first(where: { $0.id.lowercased() == id }) { return exact }
        guard let wanted = family(of: id, line: line, route: route) else { return nil }
        func nearest(_ key: String) -> FirstPartyModelDescriptor? {
            var best: (row: FirstPartyModelDescriptor, version: [Int])?
            for row in shipped {
                guard let candidate = family(of: row.id, line: nil, route: route), candidate.key == key,
                      compare(candidate.version, wanted.version) <= 0 else { continue }
                if best.map({ compare(candidate.version, $0.version) > 0 }) ?? true { best = (row, candidate.version) }
            }
            return best?.row
        }
        return nearest(wanted.key) ?? (route != "moonshot" && wanted.key.hasSuffix("-pro") ? nearest(String(wanted.key.dropLast(4))) : nil)
    }

    private static func family(of id: String, line statedLine: String?, route: String) -> Family? {
        let tokens = id.lowercased().split(separator: "-").map(String.init)
        if route == "moonshot" {
            let numbered = tokens.dropFirst(tokens.first == "kimi" ? 1 : 0)
            guard let head = numbered.first, head.hasPrefix("k"), let version = dotted(String(head.dropFirst())) else { return nil }
            return Family(key: "kimi|" + numbered.dropFirst().joined(separator: "-"), version: version)
        }
        guard tokens.count >= 2 else { return nil }
        switch route {
        case "anthropic", "anthropic_oauth_direct":
            // claude-<line>-<major>[-<minor>][-<date>]; Mythos follows Fable. Anthropic's stated line wins over the id's.
            let lines: Set<String> = ["opus", "sonnet", "haiku", "fable", "mythos"]
            guard tokens[0] == "claude", lines.contains(tokens[1]) else { return nil }
            var line = statedLine?.lowercased() ?? tokens[1]
            if line == "mythos" { line = "fable" }
            guard lines.contains(line) else { return nil }
            let version = tokens.dropFirst(2).prefix { $0.count <= 3 && $0.allSatisfy(\.isNumber) }.compactMap { Int($0) }
            return version.isEmpty ? nil : Family(key: "claude-" + line, version: version)
        case "openai":
            guard tokens[0] == "gpt", let version = dotted(tokens[1]) else { return nil }
            var rest = Array(tokens.dropFirst(2))
            if rest.count >= 3, rest.suffix(3).map(\.count) == [4, 2, 2], rest.suffix(3).allSatisfy({ $0.allSatisfy(\.isNumber) }) {
                rest.removeLast(3)
            }
            let variant = rest.joined(separator: "-")
            guard ["", "sol", "terra", "luna", "astra", "pro", "mini"].contains(variant.hasSuffix("-pro") ? String(variant.dropLast(4)) : variant) else {
                return nil
            }
            return Family(key: "gpt-" + variant, version: version)
        case "xai_oauth_direct":
            guard tokens[0] == "grok" else { return nil }
            let line: String
            let version: [Int]
            if let numbered = dotted(tokens[1]) {
                line = "grok"
                version = numbered
            } else {
                guard tokens.count >= 3, let numbered = dotted(tokens[2]) else { return nil }
                line = tokens[1]
                version = numbered
            }
            let lower = id.lowercased()
            let variant = lower.contains("multi-agent") ? "multi-agent"
                : lower.contains("non-reasoning") ? "non-reasoning"
                : lower.contains("reasoning") ? "reasoning" : ""
            return Family(key: line + "|" + variant, version: version)
        case "meta":
            guard tokens[0] == "muse", tokens.count >= 3, let version = dotted(tokens[2]) else { return nil }
            return Family(key: "muse-" + tokens[1] + "|" + tokens.dropFirst(3).joined(separator: "-"), version: version)
        default:
            return nil
        }
    }

    private static func dotted(_ token: String) -> [Int]? {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) else { return nil }
        let numbers = parts.compactMap { Int($0) }
        return numbers.count == parts.count ? numbers : nil
    }

    private static func compare(_ lhs: [Int], _ rhs: [Int]) -> Int {
        for index in 0..<max(lhs.count, rhs.count) {
            let left = index < lhs.count ? lhs[index] : 0
            let right = index < rhs.count ? rhs[index] : 0
            if left != right { return left < right ? -1 : 1 }
        }
        return 0
    }

    private static func displayName(_ id: String) -> String {
        let words = id.split(separator: "-").map { part -> String in
            switch part.lowercased() {
            case "gpt": "GPT"
            case "grok": "Grok"
            case "muse": "Muse"
            case "gemini": "Gemini"
            default: part.prefix(1).uppercased() + String(part.dropFirst())
            }
        }
        if words.first == "GPT", words.count > 1 { return (["GPT-" + words[1]] + words.dropFirst(2)).joined(separator: " ") }
        return words.joined(separator: " ")
    }
}
