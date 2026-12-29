import Foundation
import NativeAgentShared
// Blueprint: | `MemoryManagerPromise+Manner.swift` | The conduct a reply undertakes, its original clause and the exchange behind a GROWTH paragraph |

extension MemoryManagerPromise {
    package struct Manner: Codable, Sendable {
        let words: String
        let source: String

        init?(words: String?, source: String) {
            guard let words = words.trimmedNonEmpty, words.contains(where: \.isLetter),
                  !words.contains(where: \.isNewline), !words.contains("\u{0}"),
                  !words.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation || $0.value == 0xfe0f }),
                  Self.clauses(words).count == 1 else { return nil }
            self.words = words
            self.source = source
        }

        package init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            if let clause = try? value.decode(String.self) {
                words = clause
                source = clause
            } else {
                let row = try decoder.container(keyedBy: CodingKeys.self)
                words = try row.decode(String.self, forKey: .words)
                source = try row.decode(String.self, forKey: .source)
            }
        }

        func alreadyHeld(in text: String) -> Bool {
            let key = MemoryStorage.sameWordsKey(words)
            if Self.clauses(text).contains(where: { MemoryStorage.sameWordsKey($0) == key }) { return true }
            return MemoryManagerPromise.clause(words, in: text) != nil || MemoryManagerPromise.quoted(source, in: text)
        }

        private static func clauses(_ text: String) -> [String] {
            var result: [String] = []
            text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .bySentences) { sentence, _, _, _ in
                if let sentence { result.append(sentence) }
            }
            return result
        }
    }
}

extension SelfInMind {
    package struct Undertaking: Codable, Sendable {
        let moment: String
        package let occasion: String
        package let clause: String

        func origin() throws -> String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            return SelfInMind.undertakenPrefix + (try encoder.encode(self)).base64EncodedString()
        }

        package static func read(_ origin: String?) -> Self? {
            guard let origin, origin.hasPrefix(SelfInMind.undertakenPrefix),
                  let data = Data(base64Encoded: String(origin.dropFirst(SelfInMind.undertakenPrefix.count))) else { return nil }
            return try? JSONDecoder().decode(Self.self, from: data)
        }
    }
}
