import Foundation
import PersistenceCore
// Blueprint: | `ReadOrder.swift` | The one ordering vocabulary of collection reads: in a field whose every choice is an ordering, each natural spelling of newest or oldest first reads as the field's own word for that direction |

enum ReadOrder: Sendable, Equatable {
    case newest, oldest

    init?(_ spelling: String) {
        let word = spelling.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: "-", with: "_").replacingOccurrences(of: " ", with: "_")
        if Self.newestWords.contains(word) { self = .newest }
        else if Self.oldestWords.contains(word) { self = .oldest }
        else { return nil }
    }

    private static let newestWords: Set<String> = ["newest", "newest_first", "latest", "latest_first", "recent", "most_recent",
        "recent_first", "desc", "descending", "newest_to_oldest", "reverse_chronological"]
    private static let oldestWords: Set<String> = ["oldest", "oldest_first", "earliest", "earliest_first", "least_recent", "stale",
        "stalest", "asc", "ascending", "oldest_to_newest", "chronological"]

    static func spelled(_ value: JSONValue, choices: [JSONValue]) -> JSONValue? {
        let named = choices.filter { $0 != .null }
        guard case .string(let text) = value, !choices.contains(value), let order = ReadOrder(text),
              named.allSatisfy({ $0.stringValue.flatMap(ReadOrder.init) != nil }) else { return nil }
        let same = named.filter { $0.stringValue.flatMap(ReadOrder.init) == order }
        return same.count == 1 ? same[0] : nil
    }
}
