import Foundation
import SwiftUI
// Blueprint: | `FaceFound.swift` | `FaceFound`: Find's one rule for a row (the words asked for, in its title, its detail, its value or its inline cells' titles, each by itself: `holds`) and the wash behind those words where the row draws them, the text that holds them drawn whole; a section hands its rows the words it was matched by as `faceFinds`, or the words a search outside it was read for (`faceLights`, from the reading's own request: the whole phrase, or each of its words where the phrase is not); where the chat's Find holds the row (`findMarks`) its own marks stand instead, and the text that holds the found place is drawn whole |

enum FaceFound {
    static func matches(_ row: PartFace.Row, _ query: String) -> Bool {
        holds(row.title, query) || holds(row.detail, query) || holds(row.value, query) || row.group.contains { holds($0.title, query) }
    }

    static func holds(_ words: String?, _ query: String) -> Bool {
        !query.isEmpty && words.map { !asked($0, query).isEmpty } == true
    }

    static func lights(_ typed: String) -> String {
        let words = typed.split(whereSeparator: \.isWhitespace).map(String.init)
        return (words.count > 1 ? [words.joined(separator: " ")] + words : words).joined(separator: String(separator))
    }

    private static let separator: Character = "\u{1F}"

    private static func asked(_ words: String, _ query: String) -> [String] {
        let parts = query.contains(separator) ? query.split(separator: separator).map(String.init) : [query]
        let held = parts.filter { words.range(of: $0, options: compares, locale: .current) != nil }
        return held.first == parts.first ? Array(held.prefix(1)) : held
    }

    private static let compares: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]

    static func opens(_ words: String?, _ query: String, _ found: FindMarks?, _ kind: FindMarks.Kind) -> Bool {
        found?.landing(at: kind) != nil || holds(words, query)
    }

    static func text(_ words: String, _ query: String) -> Text { query.isEmpty ? Text(words) : Text(washed(words, query)) }

    static func washed(_ words: String, _ query: String, _ found: FindMarks? = nil, _ kind: FindMarks.Kind? = nil) -> AttributedString {
        var marked = AttributedString(words)
        if let found, let kind { return found.grounded(marked, kind) }
        guard !query.isEmpty else { return marked }
        for part in asked(words, query) {
            var from = marked.startIndex
            while from < marked.endIndex, let match = marked[from...].range(of: part, options: compares, locale: .current) {
                marked[match].backgroundColor = Color.primary.opacity(0.2)
                from = match.upperBound
            }
        }
        return marked
    }
}

extension EnvironmentValues {
    @Entry var faceFinds = ""
    @Entry var faceLights = ""
    @Entry var faceFollowsMore: String?
}

public extension View {
    func faceSearch(following words: String) -> some View {
        environment(\.faceFollowsMore, words)
    }
}
