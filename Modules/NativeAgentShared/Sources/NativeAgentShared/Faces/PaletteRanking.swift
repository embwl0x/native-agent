import Foundation
// Blueprint: | `PaletteRanking.swift` | How an open palette's candidates answer the words typed: their words made ready once, titles and Desk aliases before details, words in any order and Desk letters in order, with matching passages and a count before the display limit |

public struct PaletteRanking: Sendable {
    private struct Entry: Sendable {
        let candidate: PaletteCandidate
        let title: SearchWords
        let detail: SearchWords
        let words: SearchWords

        init(_ candidate: PaletteCandidate) {
            self.candidate = candidate
            title = SearchWords(candidate.row.title)
            detail = SearchWords(candidate.row.detail ?? "")
            words = SearchWords(candidate.words ?? "")
        }

        var activeDeskItem: Bool {
            if case .desk(_, .some) = candidate.target { return true }
            return false
        }

        func rank(_ query: SearchWords, _ each: [SearchWords]) -> Int? {
            if title == query { return 0 }
            if title.hasPrefix(query) { return 1 }
            if case .desk = candidate.target, words.hasPrefix(query) { return 1 }
            if detail.hasPrefix(query) { return 2 }
            if title.contains(query) { return 3 }
            if each.count > 1, each.allSatisfy({ title.contains($0) }) { return 4 }
            if detail.contains(query) { return 5 }
            if words.contains(query) { return 6 }
            if each.count > 1, each.allSatisfy({ title.contains($0) || detail.contains($0) || words.contains($0) }) { return 7 }
            if case .desk = candidate.target, words.holdsInOrder(query) { return 8 }
            return nil
        }
    }

    public static let shownAtOnce = 12
    private let entries: [Entry]
    private let shownFirst: [PaletteCandidate]
    private let ids: Set<String>

    public init(_ candidates: [PaletteCandidate] = []) {
        entries = candidates.map(Entry.init)
        shownFirst = candidates.filter(\.shownFirst)
        ids = Set(candidates.map(\.id))
    }

    @concurrent public static func prepared(_ candidates: [PaletteCandidate]) async -> PaletteRanking { PaletteRanking(candidates) }

    public static func words(_ query: String) -> String { query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

    public func matches(_ query: String, deskOnly: Bool, passages: PalettePassagesFace? = nil) -> (shown: [PaletteCandidate], count: Int) {
        let query = Self.words(query)
        if query.isEmpty && !deskOnly { return (Array(shownFirst.prefix(Self.shownAtOnce)), shownFirst.count) }
        let typed = SearchWords(query), each = SearchWords.each(in: query)
        var ranked: [[Int]] = Array(repeating: [], count: 9)
        for index in entries.indices {
            if deskOnly && !entries[index].activeDeskItem { continue }
            if let rank = entries[index].rank(typed, each) { ranked[rank].append(index) }
        }
        let partial = ranked.removeLast()
        let found = Array(ranked.joined())
        var shown = found.prefix(Self.shownAtOnce).map { entries[$0].candidate }
        let answer = passages.flatMap { !deskOnly && $0.query == query ? $0 : nil }
        var named = Set<String>()
        if answer != nil { named = Set(found.map { entries[$0].candidate.id }) }
        let inside = answer?.candidates.filter { candidate in
            switch candidate.target {
            case .conversation(_, .some), .archived: break
            default: guard ids.contains(candidate.id) else { return false }
            }
            return named.insert(candidate.id).inserted
        } ?? []
        shown += inside.prefix(Self.shownAtOnce - shown.count)
        shown += partial.prefix(Self.shownAtOnce - shown.count).map { entries[$0].candidate }
        return (shown, found.count + partial.count + inside.count + (answer?.additionalMessages ?? 0))
    }
}
