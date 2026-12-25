import Foundation
// Blueprint: | `PersonsWords.swift` | What the user said in this turn, joined messages included, and when they last said something in it |

public struct PersonsWords: Sendable {
    public let words: String
    public let at: Date
    public init(words: String, at: Date) { self.words = words; self.at = at }

    package func holds(wordsOf said: String) -> Bool {
        let own = words.lowercased()
        let kept = said.lowercased().split { !$0.isLetter && !$0.isNumber }.filter { $0.count > 3 && $0 != "user" }
        return !kept.isEmpty && kept.allSatisfy { own.contains($0.prefix(max(4, $0.count - 2))) }
    }
}
