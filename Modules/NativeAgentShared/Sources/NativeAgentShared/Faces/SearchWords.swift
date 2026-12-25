import Foundation
// Blueprint: | `SearchWords.swift` | `SearchWords`: text made ready to be searched once, folded to one case, width and spelling, with ordered letters compared whole |

public struct SearchWords: Sendable, Equatable {
    private let text: String

    public init(_ text: String) {
        let plain = Self.folded(FindWords.spelling(text))
        guard plain.utf8.contains(where: { $0 >= 0x80 }) else { self.text = plain.isEmpty ? text : plain; return }
        let bare = plain.folding(options: .diacriticInsensitive, locale: nil).precomposedStringWithCanonicalMapping
        self.text = bare.isEmpty ? plain : bare
    }

    private static func folded(_ text: String) -> String {
        if text.utf8.allSatisfy({ $0 < 0x80 }) { return text.lowercased() }
        return text.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil).precomposedStringWithCanonicalMapping
    }

    @concurrent public static func prepared(_ texts: [String: String]) async -> [String: SearchWords] { texts.mapValues(SearchWords.init) }

    public static func each(in text: String) -> [SearchWords] { TextBoundary.searchTerms(text).map(SearchWords.init) }

    public var isEmpty: Bool { text.isEmpty }

    public func hasPrefix(_ other: SearchWords) -> Bool { text.utf8.starts(with: other.text.utf8) }

    public func contains(_ other: SearchWords) -> Bool { text.utf8.contains(other.text.utf8) }

    public func holdsInOrder(_ other: SearchWords) -> Bool {
        func ordered<C: Collection>(_ text: C, _ query: C) -> Bool where C.Element: Equatable {
            var letters = query.makeIterator(), next = letters.next()
            for letter in text where letter == next {
                next = letters.next()
                if next == nil { return true }
            }
            return next == nil
        }
        return other.text.utf8.allSatisfy { $0 < 0x80 } ? ordered(text.utf8, other.text.utf8) : ordered(text, other.text)
    }
}
