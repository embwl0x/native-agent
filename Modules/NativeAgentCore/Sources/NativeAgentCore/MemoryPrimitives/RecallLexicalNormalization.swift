import Foundation
import NativeAgentShared
import NaturalLanguage
import Synchronization
// Blueprint: | `RecallLexicalNormalization.swift` | `characterEditDistance`, `RecallLexicalNormalization`: the words of a text in any language, cut by the system's word breaker where a script writes them together, those of them that carry the meaning by the system's own grammar, and the system's word forms for recall, distinct from the stable terms of the chat index; Core forwarding to Shared's `fnv1a64` |

public func fnv1a64(_ text: String, seed: UInt64 = StableHash.fnv1a64OffsetBasis) -> UInt64 {
    StableHash.fnv1a64(text, seed: seed)
}

public func characterEditDistance(_ a: [Character], _ b: [Character]) -> Int {
    if a.count < b.count { return characterEditDistance(b, a) }
    var row = Array(0...b.count)
    for (i, character) in a.enumerated() {
        var diagonal = row[0]
        row[0] = i + 1
        for (j, other) in b.enumerated() {
            let above = row[j + 1]
            row[j + 1] = min(row[j] + 1, above + 1, diagonal + (character == other ? 0 : 1))
            diagonal = above
        }
    }
    return row[b.count]
}

public enum RecallLexicalNormalization {
    public static func searchKey(_ text: String) -> String {
        if text.utf8.allSatisfy({ $0 < 128 }) { return text.lowercased() }
        return text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).precomposedStringWithCanonicalMapping
    }

    public static func words(_ text: String) -> [String] {
        lazy var breaker = NLTokenizer(unit: .word)
        let bytes = Array(text.utf8)
        var words: [String] = [], start = 0, isASCII = true
        for at in 0...bytes.count {
            if at < bytes.count {
                switch bytes[at] {
                case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: continue
                case 0x80...: isASCII = false; continue
                default: break
                }
            }
            if !isASCII {
                words += String(decoding: bytes[max(0, start - 1)..<at], as: UTF8.self).split { !$0.isLetter && !$0.isNumber }
                    .flatMap { TextBoundary.parted(String($0), by: breaker) }
            } else if start < at { words.append(String(decoding: bytes[start..<at], as: UTF8.self)) }
            start = at + 1
            isASCII = true
        }
        return words
    }

    public static func tellingWords(_ text: String) -> [String] {
        let joining = joiningWords(text, and: [.number])
        return words(text.lowercased()).filter { $0.utf8.count >= 4 && !joining.contains($0) }
    }

    public static func joiningWords(_ text: String, and more: Set<NLTag> = []) -> Set<String> {
        let classes = joiningClasses.union(more)
        return grammar.withLock { grammar in
            var joining = Set<String>()
            grammar.string = text
            grammar.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .lexicalClass,
                                  options: [.omitPunctuation, .omitWhitespace]) { tag, range in
                if let tag, classes.contains(tag) { joining.formUnion(words(text[range].lowercased())) }
                return true
            }
            return joining
        }
    }

    private static let joiningClasses: Set<NLTag> = [
        .pronoun, .determiner, .particle, .preposition, .conjunction, .interjection, .classifier, .adverb,
    ]

    private static let grammar = Mutex(NLTagger(tagSchemes: [.lexicalClass]))

    private static let language = UserLocale.current.language.languageCode.map { NLLanguage(rawValue: $0.identifier) }
    private static let inflections = Mutex(NLTagger(tagSchemes: [.lemma]))
    private static let canInflect = language.map { NLTagger.availableTagSchemes(for: .word, language: $0).contains(.lemma) } == true

    public static func memoryWords(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        if language == .english { return words(searchKey(text)).map(term) }
        let forms = lemmas(in: text)
        return words(text).map { searchKey(forms[$0] ?? $0) }
    }

    public static func lemmas(in text: String) -> [String: String] {
        guard !text.isEmpty, let language, language != .english, canInflect else { return [:] }
        return inflections.withLock { tagger in
            let all = text.startIndex..<text.endIndex
            tagger.string = text
            defer { tagger.string = nil }
            tagger.setLanguage(language, range: all)
            var forms: [String: String] = [:]
            tagger.enumerateTags(in: all, unit: .word, scheme: .lemma, options: [.omitWhitespace, .omitPunctuation]) { tag, range in
                if let lemma = tag?.rawValue, !lemma.isEmpty, lemma.allSatisfy(\.isLetter), text[range] != lemma {
                    forms[String(text[range])] = lemma
                }
                return true
            }
            return forms
        }
    }

    public static func term(_ token: String) -> String {
        guard token.count >= 5,
              token.utf8.allSatisfy({ $0 >= 97 && $0 <= 122 }) else { return token }
        if ["ches", "shes", "sses", "xes", "zes"].contains(where: token.hasSuffix) {
            return String(token.dropLast(2))
        }
        if token.hasSuffix("s"),
           !token.hasSuffix("ss"), !token.hasSuffix("us"), !token.hasSuffix("is") {
            return String(token.dropLast())
        }
        return token
    }
}
