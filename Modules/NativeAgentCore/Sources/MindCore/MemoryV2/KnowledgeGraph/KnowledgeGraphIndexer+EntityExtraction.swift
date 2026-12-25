import Foundation
import NaturalLanguage
// Blueprint: | `KnowledgeGraphIndexer+EntityExtraction.swift` | Names grounded in a fact, the profile and contacts, and the system’s joined names in the language of the memory |

extension KnowledgeGraphIndexer {
    typealias TermMatcher = (name: String, regex: NSRegularExpression)

    nonisolated static func namesIn(
        _ source: String, spellings: [String], knownPeople: [String], knownAgents: [String: String],
        matchers: (people: [TermMatcher], agents: [TermMatcher])
    ) -> [KnowledgeGraphExtractedEntity] {
        let content = source.precomposedStringWithCanonicalMapping
        let summary = clip(source, limit: 220)
        var ordered: [KnowledgeGraphExtractedEntity] = []
        var seen: Set<String> = []

        if let first = spellings.first, spellings.count > 1 {
            ordered.append(KnowledgeGraphExtractedEntity(name: first, type: "person", summary: summary, aliases: Array(spellings.dropFirst())))
            seen.formUnion(spellings.map { $0.lowercased() })
        }

        func add(_ rawName: String, forcedType: String? = nil) {
            guard var name = cleanEntityName(canonicalFileEntityName(rawName)) else { return }
            var type = forcedType ?? inferType(name)
            guard !seen.contains(name.lowercased()) else { return }
            if let contact = knownAgents[name.lowercased()] {
                name = contact
                type = "agent"
            }
            let key = name.lowercased()
            guard !seen.contains(key) else { return }
            seen.insert(key)
            ordered.append(KnowledgeGraphExtractedEntity(name: name, type: type, summary: summary))
        }

        let whole = NSRange(content.startIndex..<content.endIndex, in: content)
        if let only = spellings.first, content.contains(only) { add(only, forcedType: "person") }
        for person in matchers.people where person.regex.firstMatch(in: content, range: whole) != nil {
            add(person.name, forcedType: "person")
        }
        for term in matchers.agents where term.regex.firstMatch(in: content, range: whole) != nil {
            add(term.name)
        }
        let tagged = taggedNames(in: content, knownPeople: knownPeople)
        for term in brands where term.regex.firstMatch(in: content, range: whole) != nil {
            add(term.name, forcedType: tagged.first { $0.0.caseInsensitiveCompare(term.name) == .orderedSame }?.1)
        }
        for match in regexCaptures(backtickCaptureRegex, in: content, range: whole) {
            if match.allSatisfy(\.isLetter) { continue }
            add(match)
        }
        for match in regexMatches(fileEntityRegex, in: content, range: whole) {
            add(match)
        }
        for (name, type) in tagged {
            add(name, forcedType: type)
        }

        return Array(ordered.prefix(24))
    }

    nonisolated static func contactNames(peersURL: URL, taken: Set<String>) throws -> (names: [String: String], ids: [String: String]) {
        let data: Data
        do { data = try Data(contentsOf: peersURL) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return ([:], [:]) }
        guard let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw MemoryStorageError.databaseUnavailable("""
                \(peersURL.path) is not a contact list; repair the agent's contacts before graph indexing.
                """)
        }
        let byID = Dictionary(rows.compactMap { row in (row["id"] as? String).map { ($0, row) } }, uniquingKeysWith: { first, _ in first })
        var names: [String: String] = [:]
        var ids: [String: String] = [:]
        var shared: Set<String> = []
        var firstWords: [String: Set<String>] = [:]
        let grammar = NLTagger(tagSchemes: [.lexicalClass])
        for row in rows {
            let owner = (row["who"] as? String).flatMap { byID[$0] } ?? row
            guard let contact = (owner["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !contact.isEmpty else { continue }
            if let id = owner["id"] as? String, !id.isEmpty {
                if let known = ids[contact.lowercased()], known != "peer:" + id { shared.insert(contact.lowercased()) }
                ids[contact.lowercased()] = "peer:" + id
            }
            var written = [row["name"] as? String ?? ""] + ((row["handles"] as? [String]) ?? []).filter { !$0.contains(":") }
            if let host = (row["endpoint"] as? String).flatMap(URL.init(string:))?.host?.replacingOccurrences(of: "-", with: " "),
               host.allSatisfy({ $0.isLetter || $0 == " " }) {
                written.append(host)
            }
            for raw in written {
                guard let name = cleanEntityName(raw) else { continue }
                if names[name.lowercased()] == nil { names[name.lowercased()] = contact }
                let words = name.split(separator: " ").map(String.init)
                guard words.count > 1, let first = words.first, first.count >= 3, first.allSatisfy(\.isLetter) else { continue }
                grammar.string = name
                if canName(grammar, at: name.startIndex) { firstWords[first.lowercased(), default: []].insert(contact) }
            }
        }
        for (word, owners) in firstWords where owners.count == 1 && names[word] == nil && !taken.contains(word) {
            names[word] = owners.first
        }
        for name in shared { ids[name] = nil }
        return (names, ids)
    }

    private static func canName(_ tagger: NLTagger, at index: String.Index) -> Bool {
        switch tagger.tag(at: index, unit: .word, scheme: .lexicalClass).0 {
        case .pronoun?, .determiner?, .particle?, .preposition?, .number?, .conjunction?, .interjection?, .classifier?: false
        default: true
        }
    }

    private static func standsApart(_ name: String, _ type: String, _ range: Range<String.Index>, in content: String, _ tagger: NLTagger) -> Bool {
        let before = content[..<range.lowerBound].last { !$0.isWhitespace }
        guard before.map({ !$0.isLetter && !$0.isNumber && !",'’\"”(/&".contains($0) }) ?? true else { return true }
        let after = content[range.upperBound...]
        guard type == "person" else { return after.contains(name) }
        guard let next = after.firstIndex(where: { !$0.isWhitespace }), content[next].isLetter else { return true }
        switch tagger.tag(at: next, unit: .word, scheme: .lexicalClass).0 {
        case .noun?, .pronoun?, .determiner?, .adjective?, .number?: return false
        default: return true
        }
    }

    private nonisolated static func taggedNames(
        in content: String,
        knownPeople: [String]
    ) -> [(String, String)] {
        let tagger = NLTagger(tagSchemes: [.nameType, .lexicalClass])
        tagger.string = content
        var found: [(String, String)] = []
        tagger.enumerateTags(
            in: content.startIndex..<content.endIndex,
            unit: .word,
            scheme: .nameType,
            options: [.omitPunctuation, .omitWhitespace, .joinNames]
        ) { tag, range in
            let name = String(content[range]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard name.count >= 2 else { return true }
            let type: String
            switch tag {
            case .personalName?: type = "person"
            case .placeName?: type = "place"
            case .organizationName?: type = "organization"
            default: return true
            }
            let tokens = name.split(whereSeparator: \.isWhitespace)
            if tokens.count == 1 {
                if isUppercaseAcronym(name) || !canName(tagger, at: range.lowerBound) || !standsApart(name, type, range, in: content, tagger) { return true }
            } else if type == "person", tokens.dropFirst().contains(where: { token in
                knownPeople.contains { $0.caseInsensitiveCompare(String(token)) == .orderedSame }
            }) {
                return true
            }
            found.append((name, type))
            return true
        }
        return found
    }

    private static func regexMatches(_ regex: NSRegularExpression?, in text: String, range: NSRange) -> [String] {
        guard let regex else { return [] }
        return regex.matches(in: text, range: range).compactMap { match in
            guard let r = Range(match.range(at: 0), in: text) else { return nil }
            return String(text[r])
        }
    }

    static func nameMatchers(people: [String], agents: [String: String]) -> (people: [TermMatcher], agents: [TermMatcher]) {
        let ordered = agents.keys.sorted { $0.count != $1.count ? $0.count > $1.count : $0 < $1 }
        return (people.filter { !$0.isEmpty }.compactMap(termMatcher), ordered.compactMap(termMatcher))
    }

    private static func termMatcher(_ name: String) -> TermMatcher? {
        let pattern = "\\b" + NSRegularExpression.escapedPattern(for: name.precomposedStringWithCanonicalMapping) + "\\b"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        return (name, regex)
    }

    private static func regexCaptures(_ regex: NSRegularExpression?, in text: String, range: NSRange) -> [String] {
        guard let regex else { return [] }
        return regex.matches(in: text, range: range).compactMap { match in
            guard match.numberOfRanges > 1,
                  let r = Range(match.range(at: 1), in: text) else {
                return nil
            }
            return String(text[r])
        }
    }

    private static func cleanEntityName(_ raw: String) -> String? {
        let collapsed = raw
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?()[]{}\"'"))
        guard !collapsed.isEmpty, collapsed.count <= 80 else { return nil }
        guard collapsed.rangeOfCharacter(from: .letters) != nil else { return nil }
        return collapsed
    }

    private static func canonicalFileEntityName(_ raw: String) -> String {
        let normalized = raw.replacingOccurrences(of: "\\", with: "/")
        let basename = normalized.split(separator: "/").last.map(String.init) ?? normalized
        let upper = basename.uppercased()
        return canonicalPersonaDocuments[upper] ?? raw
    }

    private nonisolated static func isUppercaseAcronym(_ token: String) -> Bool {
        let letters = token.filter(\.isLetter)
        return (2...5).contains(letters.count) && letters.allSatisfy(\.isUppercase)
    }

    private static func inferType(_ name: String) -> String {
        let lower = name.lowercased()
        if ["user", "the user", "assistant", "the assistant"].contains(lower) {
            return "person"
        }
        if lower.hasSuffix(".md") || lower.hasSuffix(".json") || lower.hasSuffix(".swift")
            || lower.hasSuffix(".app") || lower.hasSuffix(".sqlite") {
            return "tool"
        }
        return "concept"
    }

    private static let backtickCaptureRegex = try? NSRegularExpression(pattern: #"`([^`]{2,80})`"#)
    private static let fileEntityRegex = try? NSRegularExpression(
        pattern: #"\b[\p{L}\p{M}\p{N}_./-]+\.(?:app|md|json|swift|sqlite|mlpackage|mlmodelc)\b"#
    )
    private static let brands: [TermMatcher] = [
        "NativeAgent", "Claude", "GPT", "Astra", "Gemini", "Kimi", "Grok", "Mistral", "Llama", "DeepSeek", "Swift", "CoreML", "Core ML",
        "Apple", "macOS", "Telegram", "OpenAI", "Anthropic", "MCP", "Hermes", "OpenClaw",
    ].compactMap(termMatcher)

    private static let canonicalPersonaDocuments: [String: String] = [
        "SOUL.MD": "SOUL.md",
        "VOICE.MD": "VOICE.md",
        "USER.MD": "USER.md",
        "GROWTH.MD": "GROWTH.md",
        "AGENTS.MD": "AGENTS.md",
    ]
}
