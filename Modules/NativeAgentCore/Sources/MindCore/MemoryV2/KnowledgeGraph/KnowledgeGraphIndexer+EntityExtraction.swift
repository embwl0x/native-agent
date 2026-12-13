import Foundation
import NaturalLanguage
// Blueprint: | `KnowledgeGraphIndexer+EntityExtraction.swift` | `KnowledgeGraphIndexer`: `extractCorpus`, `taggedNameIsCredible` |

extension KnowledgeGraphIndexer {
    typealias StatedAliases = [String: (name: String, type: String, alias: String)]
    typealias TermMatcher = (name: String, regex: NSRegularExpression)

    nonisolated static func extractCorpus(_ contents: [String], knownPeople: [String],
                                          knownAgents: [String: String]) -> [[KnowledgeGraphExtractedEntity]] {
        let matchers = nameMatchers(people: knownPeople, agents: knownAgents)
        let found = contents.map { namesIn($0, knownPeople: knownPeople, knownAgents: knownAgents, matchers: matchers) }
        let aliases = statedAliases(zip(contents, found).map { (content: $0, entities: $1) }, knownPeople: knownPeople,
                                    knownAgents: knownAgents)
        let mentions = aliasMatchers(aliases)
        return zip(contents, found).map {
            resolvingAliases($1, in: $0, aliases: aliases, matchers: mentions, knownPeople: knownPeople, knownAgents: knownAgents)
        }
    }

    nonisolated static func namesIn(
        _ content: String, knownPeople: [String], knownAgents: [String: String], matchers: (people: [TermMatcher], agents: [TermMatcher])
    ) -> [KnowledgeGraphExtractedEntity] {
        let summary = "Mentioned in memory: \(clip(content, limit: 220))"
        var ordered: [KnowledgeGraphExtractedEntity] = []
        var seen: Set<String> = []

        func add(_ rawName: String, forcedType: String? = nil) {
            guard var name = cleanEntityName(canonicalFileEntityName(rawName)) else { return }
            var type = forcedType ?? inferType(name)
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
        for person in matchers.people where person.regex.firstMatch(in: content, range: whole) != nil {
            add(person.name, forcedType: "person")
        }
        for term in matchers.agents where term.regex.firstMatch(in: content, range: whole) != nil {
            add(term.name)
        }
        let tagged = taggedNames(in: content, knownPeople: knownPeople)
        for term in knownTerms where term.regex.firstMatch(in: content, range: whole) != nil {
            add(term.name, forcedType: tagged.first { $0.0.lowercased() == term.name.lowercased() }?.1)
        }

        for match in regexCaptures(backtickCaptureRegex, in: content, range: whole) {
            if let bareASCIIWordRegex,
               bareASCIIWordRegex.firstMatch(in: match, range: NSRange(match.startIndex..<match.endIndex, in: match)) != nil {
                continue
            }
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

    nonisolated static func statedAliasPairs(in content: String, names: [String]) -> [(String, String)] {
        let byKey = Dictionary(names.map { ($0.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        guard byKey.count > 1 else { return [] }
        let whole = NSRange(content.startIndex..., in: content)
        let matchingIndices = Set(aliasConnectorClues.enumerated().compactMap { index, clue -> Int? in
            if let clue, clue.firstMatch(in: content, range: whole) == nil { return nil }
            return index
        })
        guard !matchingIndices.isEmpty else { return [] }
        let alternation = byKey.values.sorted { $0.count > $1.count }.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        let name = "(?<![\\p{L}\\p{N}])(\(alternation))(?![\\p{L}\\p{N}]|['’]s\\b)"
        let owner = "(?:(?:my|your|our|his|her|their)\\s+|(?!(?:it|that|what|there|here|who|he|she|let)['’]s)[\\p{L}\\p{N}]+['’]s\\s+)"
        let aka = "(?:aka|a\\.k\\.a\\.?|also known as|known as|also called)"
        let ends = "(?=\\s*(?:[.,;:!?)\"”'’\\-–—]|$)|\\s+(?:and|but|who|which|that|so|because)\\b)"
        let quote = "[\"“'‘]?"
        let forms = [
            "\(name)\\s*,?\\s*\(aka)\\s+\(owner)?\(name)\(ends)",
            "\(name)\\s+(?:is|was)\\s+(?:just\\s+|simply\\s+|really\\s+)?\(owner)?(?:name\\s+for\\s+\(owner)?)?\(name)\(ends)",
            "\(name)\\s+(?:is|was)\\s+(?:also\\s+)?(?:named|called|nicknamed|known\\s+as)\\s+\(quote)\(name)\(ends)",
            "\(name)\\s*,\\s*(?:named|called|nicknamed)\\s+\(quote)\(name)\(ends)",
            "\(name)\\s+(?:goes|went)\\s+by\\s+\(quote)\(name)\(ends)",
        ]
        var pairs: [(String, String)] = []
        for (index, form) in forms.enumerated() where matchingIndices.contains(index) {
            guard let regex = try? NSRegularExpression(pattern: form, options: [.caseInsensitive]) else { continue }
            for match in regex.matches(in: content, range: whole) {
                guard let first = Range(match.range(at: 1), in: content), let second = Range(match.range(at: 2), in: content),
                      let a = byKey[content[first].lowercased()], let b = byKey[content[second].lowercased()],
                      a.lowercased() != b.lowercased() else { continue }
                pairs.append((a, b))
            }
        }
        return pairs
    }

    nonisolated static func statedAliases(_ texts: [(content: String, entities: [KnowledgeGraphExtractedEntity])],
                                          knownPeople: [String], knownAgents: [String: String] = [:]) -> StatedAliases {
        var parent: [String: String] = [:]
        var written: [String: String] = [:]
        var order: [String] = []
        func root(_ key: String) -> String {
            var key = key
            while let next = parent[key], next != key { key = next }
            return key
        }
        for text in texts {
            for (a, b) in statedAliasPairs(in: text.content, names: text.entities.map(\.name)) {
                for name in [a, b] where written[name.lowercased()] == nil {
                    written[name.lowercased()] = name
                    parent[name.lowercased()] = name.lowercased()
                    order.append(name.lowercased())
                }
                let (left, right) = (root(a.lowercased()), root(b.lowercased()))
                if left != right { parent[right] = left }
            }
        }
        var groups: [String: [String]] = [:]
        for key in order { groups[root(key), default: []].append(key) }
        let people = knownPeople.map { $0.lowercased() }
        let contacts = Set(knownAgents.values.map { $0.lowercased() })
        var aliases: StatedAliases = [:]
        for members in groups.values {
            let kept = people.first { members.contains($0) } ?? members.first { contacts.contains($0) } ?? members[0]
            let name = knownPeople.first { $0.lowercased() == kept } ?? knownAgents.values.first { $0.lowercased() == kept }
                ?? written[kept] ?? kept
            let stated = texts.lazy.flatMap { $0.entities }.first { members.contains($0.name.lowercased()) && $0.type != "concept" }?.type
            let type = people.contains(kept) ? "person" : contacts.contains(kept) ? "agent" : stated ?? "concept"
            for key in members where key != kept { aliases[key] = (name, type, written[key] ?? key) }
        }
        return aliases
    }

    nonisolated static func resolvingAliases(
        _ found: [KnowledgeGraphExtractedEntity], in content: String, aliases: StatedAliases, matchers: [TermMatcher], knownPeople: [String],
        knownAgents: [String: String] = [:]
    ) -> [KnowledgeGraphExtractedEntity] {
        guard !aliases.isEmpty else { return found }
        let people = Set(knownPeople.map { $0.lowercased() })
        let contacts = Set(knownAgents.values.map { $0.lowercased() })
        let summary = "Mentioned in memory: \(clip(content, limit: 220))"
        var mentioned = found
        let whole = NSRange(content.startIndex..<content.endIndex, in: content)
        for (key, regex) in matchers where !found.contains(where: { $0.name.lowercased() == key }) {
            guard let entry = aliases[key], regex.firstMatch(in: content, range: whole) != nil else { continue }
            mentioned.append(KnowledgeGraphExtractedEntity(name: entry.alias, type: entry.type, summary: summary))
        }
        let types = Dictionary(aliases.values.map { ($0.name.lowercased(), $0.type) }, uniquingKeysWith: { first, _ in first })
        var ordered: [KnowledgeGraphExtractedEntity] = []
        for entity in mentioned {
            let name = aliases[entity.name.lowercased()]?.name ?? entity.name
            guard !ordered.contains(where: { $0.name.lowercased() == name.lowercased() }) else { continue }
            let known = aliases.values.filter { $0.name.lowercased() == name.lowercased() }.map(\.alias).sorted()
            let type = types[name.lowercased()] ?? (people.contains(name.lowercased()) ? "person"
                : contacts.contains(name.lowercased()) ? "agent" : entity.type)
            ordered.append(KnowledgeGraphExtractedEntity(name: name, type: type, summary: entity.summary, aliases: known))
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
                if words.count > 1, let first = words.first, first.count >= 3, first.allSatisfy(\.isLetter),
                   cleanEntityName(first) != nil {
                    firstWords[first.lowercased(), default: []].insert(contact)
                }
            }
        }
        for (word, owners) in firstWords where owners.count == 1 && names[word] == nil && !taken.contains(word) {
            names[word] = owners.first
        }
        for name in shared { ids[name] = nil }
        return (names, ids)
    }

    private nonisolated static func taggedNames(
        in content: String,
        knownPeople: [String]
    ) -> [(String, String)] {
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = content
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(content)
        if let language = recognizer.dominantLanguage {
            tagger.setLanguage(language, range: content.startIndex..<content.endIndex)
        }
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
            guard taggedNameIsCredible(name, type: type, range: range, in: content, knownPeople: knownPeople) else {
                return true
            }
            found.append((name, type))
            return true
        }
        return found
    }

    private nonisolated static let nameParticles: Set<String> = [
        "de", "van", "von", "der", "den", "di", "da", "la", "le", "du", "of", "y", "and", "del", "al", "bin", "ibn",
    ]
    private nonisolated static let roleNouns: Set<String> = [
        "architect", "staff", "officer", "engineer", "manager", "assistant", "director", "chief",
        "princess", "queen", "doll", "lead", "head", "president", "secretary",
    ]
    private nonisolated static let attributivePlaceFollowers: Set<String> = [
        "time", "timezone", "style", "manual", "standard",
    ]

    nonisolated static func taggedNameIsCredible(
        _ name: String,
        type: String,
        range: Range<String.Index>,
        in content: String,
        knownPeople: [String]
    ) -> Bool {
        let tokens = name.split(separator: " ").map(String.init)
        let lowerKnown = knownPeople.map { $0.lowercased() }
        if lowerKnown.contains(name.lowercased()) { return true }
        if tokens.count > 1,
           tokens.contains(where: { ($0.first?.isLowercase ?? false) && !nameParticles.contains($0.lowercased()) }) {
            return false
        }
        if type == "person", tokens.count > 1,
           let known = lowerKnown.first(where: { tokens.map { $0.lowercased() }.contains($0) }),
           tokens.first?.lowercased() != known {
            return false
        }
        if tokens.count == 1, name.count <= 5, name == name.uppercased(),
           name.rangeOfCharacter(from: .lowercaseLetters) == nil {
            return false
        }
        if tokens.count > 1, tokens.contains(where: isAcronymFragmentToken) {
            return false
        }
        if type == "organization", tokens.count > 1,
           let last = tokens.last?.lowercased(), roleNouns.contains(last) {
            return false
        }
        let before = content[content.startIndex..<range.lowerBound]
        let after = content[range.upperBound..<content.endIndex]
        let prevWord = before.split(whereSeparator: { !$0.isLetter && $0 != "\'" }).last.map { String($0).lowercased() }
        let nextWord = after.split(whereSeparator: { !$0.isLetter }).first.map { String($0).lowercased() }
        if tokens.count == 1, type != "person", let prevWord, ["the", "a", "an"].contains(prevWord) {
            return false
        }
        if type == "place", let nextWord, attributivePlaceFollowers.contains(nextWord) {
            return false
        }
        if tokens.count == 1, isSentenceInitial(range.lowerBound, in: content) {
            if type == "person" {
                let rest = content[range.upperBound...]
                let trimmed = rest.drop(while: { $0 == " " })
                if trimmed.hasPrefix("'s") || trimmed.hasPrefix("’s") || trimmed.first == "," {
                    return true
                }
                if let nextStart = trimmed.first.map({ _ in trimmed.startIndex }) {
                    let lexical = NLTagger(tagSchemes: [.lexicalClass])
                    lexical.string = content
                    let tag = lexical.tag(at: nextStart, unit: .word, scheme: .lexicalClass).0
                    switch tag {
                    case .noun?, .pronoun?, .determiner?, .adjective?, .number?:
                        return false
                    default:
                        return true
                    }
                }
                return true
            }
            let pattern = "\\b" + NSRegularExpression.escapedPattern(for: name) + "\\b"
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return false }
            let whole = NSRange(content.startIndex..., in: content)
            let midSentence = regex.matches(in: content, range: whole).contains { match in
                guard let r = Range(match.range, in: content) else { return false }
                return !isSentenceInitial(r.lowerBound, in: content)
            }
            if !midSentence { return false }
        }
        return true
    }

    private nonisolated static func isSentenceInitial(_ index: String.Index, in content: String) -> Bool {
        let before = content[content.startIndex..<index]
        let trimmed = before.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = trimmed.last else { return true }
        return ".!?:;•-*)".contains(last)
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

    static func aliasMatchers(_ aliases: StatedAliases) -> [TermMatcher] {
        aliases.sorted { $0.key < $1.key }.compactMap { key, entry in
            guard let matcher = termMatcher(entry.alias) else { return nil }
            return (key, matcher.regex)
        }
    }

    private static func termMatcher(_ name: String) -> TermMatcher? {
        let pattern = "\\b" + NSRegularExpression.escapedPattern(for: name) + "\\b"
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
        let lower = collapsed.lowercased()
        guard !entityStopwords.contains(lower) else { return nil }
        guard collapsed.rangeOfCharacter(from: .letters) != nil else { return nil }
        let wordCount = collapsed.split(separator: " ").count
        guard wordCount <= 4 else { return nil }
        return collapsed
    }

    private static func canonicalFileEntityName(_ raw: String) -> String {
        let normalized = raw.replacingOccurrences(of: "\\", with: "/")
        let basename = normalized.split(separator: "/").last.map(String.init) ?? normalized
        let upper = basename.uppercased()
        return canonicalPersonaDocuments[upper] ?? raw
    }

    private nonisolated static func isAcronymFragmentToken(_ token: String) -> Bool {
        let letters = token.filter(\.isLetter)
        guard letters.count >= 2 else { return false }
        if letters.count <= 5, letters.allSatisfy(\.isUppercase) { return true }
        return isAcronymInflectedToken(token)
    }

    private static func isAcronymInflectedToken(_ token: String) -> Bool {
        guard let regex = acronymInflectedRegex else {
            return false
        }
        let range = NSRange(token.startIndex..<token.endIndex, in: token)
        return regex.firstMatch(in: token, range: range) != nil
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
        if lower.contains("launch") || lower.contains("sunday") || lower.contains("rem cycle") {
            return "event"
        }
        return "concept"
    }

    private static let backtickCaptureRegex = try? NSRegularExpression(pattern: #"`([^`]{2,80})`"#)
    private static let bareASCIIWordRegex = try? NSRegularExpression(pattern: "^[A-Za-z]+$")
    private static let fileEntityRegex = try? NSRegularExpression(
        pattern: #"\b[A-Za-z0-9_./-]+\.(?:app|md|json|swift|sqlite|mlpackage|mlmodelc)\b"#
    )
    private static let acronymInflectedRegex = try? NSRegularExpression(pattern: #"^[A-Z]{2,}[a-z]+$"#)
    private static let aliasConnectorClues: [NSRegularExpression?] = [
        "\\s*,?\\s*(?:aka|a\\.k\\.a\\.?|also known as|known as|also called)\\s+",
        "\\s+(?:is|was)\\s+",
        "\\s+(?:is|was)\\s+(?:also\\s+)?(?:named|called|nicknamed|known\\s+as)\\s+",
        "\\s*,\\s*(?:named|called|nicknamed)\\s+",
        "\\s+(?:goes|went)\\s+by\\s+",
    ].map { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    private static let knownTerms: [TermMatcher] = [
        "NativeAgent", "Claude", "GPT", "Astra", "Gemini", "Kimi", "Grok", "Mistral", "Llama", "DeepSeek", "Swift", "CoreML", "Core ML",
        "Apple", "macOS", "Telegram", "OpenAI", "Anthropic", "TradingView", "APNS", "MCP", "Hermes", "OpenClaw", "ClawDeck",
        "SOUL.md", "VOICE.md", "USER.md", "GROWTH.md", "AGENTS.md",
    ].compactMap(termMatcher)

    private static let canonicalPersonaDocuments: [String: String] = [
        "SOUL.MD": "SOUL.md",
        "VOICE.MD": "VOICE.md",
        "USER.MD": "USER.md",
        "GROWTH.MD": "GROWTH.md",
        "AGENTS.MD": "AGENTS.md",
    ]

    private static let entityStopwords: Set<String> = [
        "a", "an", "and", "are", "as", "at", "but", "for", "from", "how",
        "i", "i'm", "im", "in", "is", "it", "its", "listen", "no", "not", "of",
        "ok", "okay", "on", "or", "so", "that", "the", "then", "there",
        "this", "to", "we", "what", "when", "why", "yeah", "yes", "you",
        "your", "user", "the user",
        "he", "she", "her", "him", "his", "hers", "they", "them", "their",
        "theirs", "us", "our", "ours", "me", "my", "mine", "these", "those",
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday",
        "sunday", "january", "february", "march", "april", "may", "june",
        "july", "august", "september", "october", "november", "december",
        "jan", "feb", "mar", "apr", "jun", "jul", "aug", "sep", "sept",
        "oct", "nov", "dec",
        "today", "tomorrow", "yesterday", "tonight", "now", "next",
        "last", "first", "finally", "also", "just", "still", "again",
        "remember", "reminder", "update", "updated", "note", "noted",
        "todo", "fyi", "btw",
        "do", "done", "expected", "hard", "nightly", "rewrote",
        "one", "two", "three", "four", "five", "six",
        "seven", "eight", "nine", "ten", "eleven", "twelve",
    ]
}
