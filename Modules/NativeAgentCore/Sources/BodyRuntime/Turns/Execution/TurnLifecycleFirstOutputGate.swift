import Foundation
// Blueprint: | `TurnLifecycleFirstOutputGate.swift` | Tell the first words the user could read, once, and settle the last ones, once, at the time they went out: when they streamed, or now if the finished reply ends in words that did not |

actor TurnLifecycleFirstOutputGate {
    private var lastWord: Date?
    private var tail = ""
    private var settled = false

    func said(_ words: String) -> Bool {
        defer { lastWord = Date() }
        tail = String((tail + words.filter { !$0.isWhitespace }).suffix(64))
        return lastWord == nil
    }

    func settle(reply: String?) -> (at: Date, streamed: Bool, first: Bool)? {
        guard !settled else { return nil }
        settled = true
        let ending = String((reply ?? "").filter { !$0.isWhitespace }.suffix(64))
        if let lastWord, ending.isEmpty || ending.hasSuffix(tail) || tail.hasSuffix(ending) { return (lastWord, true, false) }
        return ending.isEmpty ? nil : (Date(), false, lastWord == nil)
    }
}
