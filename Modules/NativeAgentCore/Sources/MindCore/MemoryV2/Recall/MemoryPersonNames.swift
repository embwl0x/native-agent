import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MemoryPersonNames.swift` | One person's spellings grounded in a message or a checked fact, and their shared weight in recall |

package struct MemoryPersonNames: Sendable {
    package static let key = "person_spellings"

    package static func read(metadata: JSONValue?, evidence: JSONValue?, text: String) -> [String]? {
        guard let fields = metadata?.objectValue, let values = fields[key]?.arrayValue,
              fields["evidence"] == evidence else { return nil }
        let names = values.compactMap(\.stringValue)
        guard names.count == values.count else { return nil }
        if evidence?.objectValue?["speaker"] == .string("self") {
            guard evidence?.objectValue?["turn_id"]?.nonemptyString != nil,
                  case .held(let roots) = MemoryRoot.reading(metadata),
                  roots.contains(where: { $0.how == .verified && $0.through.isEmpty }),
                  verified(names, in: text) else { return nil }
            return names
        }
        return checked(names, evidence: evidence)
    }

    package static func verified(_ names: [String], in text: String) -> Bool {
        names.count > 1 && !ContextSecretContentPolicy.containsSecretLikeContent(text) && separate(names, in: text)
    }

    static func checked(_ names: [String]?, evidence: JSONValue?) -> [String]? {
        guard let names, !names.isEmpty,
              evidence?.objectValue?["speaker"] == .string(CognitiveCare.ownerKey),
              evidence?.objectValue?["message_id"]?.nonemptyString != nil,
              let words = MemoryRecallScoring.heard(in: evidence), separate(names, in: words) else { return nil }
        return names
    }

    private static func separate(_ names: [String], in words: String) -> Bool {
        guard Set(names.map { $0.lowercased() }).count == names.count,
              names.allSatisfy({ name in
                  name.count <= 80 && name.contains { $0.isLetter || $0.isNumber }
                      && name == name.trimmingCharacters(in: .whitespacesAndNewlines)
                      && !name.unicodeScalars.contains { $0.properties.generalCategory == .control }
                      && !name.contains(where: \.isNewline)
                      && !ContextSecretContentPolicy.containsSecretLikeContent(name)
              }), names.allSatisfy({ words.range(of: $0, options: .literal) != nil }) else { return false }
        func placed(_ open: ArraySlice<String>, in free: [Range<String.Index>]) -> Bool {
            guard let name = open.first else { return true }
            for (index, part) in free.enumerated() {
                var from = part.lowerBound
                while let span = words.range(of: name, options: .literal, range: from..<part.upperBound) {
                    var left = free
                    left[index] = part.lowerBound..<span.lowerBound
                    left.append(span.upperBound..<part.upperBound)
                    if placed(open.dropFirst(), in: left) { return true }
                    from = words.index(after: span.lowerBound)
                }
            }
            return false
        }
        let longestFirst: [String] = names.sorted { $0.count > $1.count }
        return placed(longestFirst[...], in: [words.startIndex..<words.endIndex])
    }

    package static func additionalNames(_ names: [String]?, in text: String, evidence: JSONValue?) -> String {
        guard let names, evidence?.objectValue?["speaker"] == .string(CognitiveCare.ownerKey) else { return "" }
        let missing = names.filter { !text.contains($0) }
        return missing.isEmpty ? "" : "[The user also said " + missing.joined(separator: ", ") + "]\n"
    }

    struct Matches {
        private var best: [Int: Double] = [:]

        func contains(_ row: Int) -> Bool { best[row] != nil }

        mutating func gain(_ weight: Double, at row: Int) -> Double {
            let held = best[row] ?? 0
            guard weight > held else { return 0 }
            best[row] = weight
            return weight - held
        }
    }

    let names: Set<String>
    let terms: Set<String>

    init(_ stated: [String]?) {
        let spellings = stated ?? []
        names = Set(spellings.map { $0.lowercased() })
        var words = Set(spellings.flatMap(MemoryRecallScoring.memoryTokens))
        for name in spellings { words.formUnion(RecallLexicalNormalization.words(RecallLexicalNormalization.searchKey(name))) }
        var fragments = Set<String>()
        for word in words where word.count > 4 && word.prefix(4).contains(where: \.isLetter) {
            for end in word.indices.dropFirst(4) { fragments.insert(String(word[..<end])) }
        }
        terms = words.union(fragments)
    }
}
