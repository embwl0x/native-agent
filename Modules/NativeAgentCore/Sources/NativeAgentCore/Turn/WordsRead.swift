import Foundation
import Synchronization
// Blueprint: | `WordsRead.swift` | `WordsRead`: whose words a turn and each call in it have read; a call's end gives them to what called it, so a script, an ability and a helper carry the union |

package final class WordsRead: TurnPart, Sendable {
    package static let unset: WordsRead? = nil
    private static let labelsHeld = 24, textLimit = 1 << 18, textsLimit = 1 << 21

    private struct Held {
        var labels: [String] = []
        var sights: [String] = []
        var texts: [(label: String, text: String)] = []
        var size = 0
        var closed = false

        mutating func add(labels: [String], sights: [String]) {
            for label in labels where !label.isEmpty {
                self.labels.removeAll { $0 == label }
                self.labels.append(label)
            }
            self.labels = Array(self.labels.suffix(WordsRead.labelsHeld))
            for sight in sights where !self.sights.contains(sight) { self.sights.append(sight) }
        }
    }

    private let caller: WordsRead?
    private let isTurn: Bool
    private let held = Mutex(Held())

    package init(under caller: WordsRead? = nil) {
        self.caller = caller
        isTurn = true
    }

    private init(callUnder caller: WordsRead) {
        self.caller = caller
        isTurn = false
    }

    package func call() -> WordsRead { WordsRead(callUnder: self) }
    package var isOutermost: Bool { !isTurn && caller?.isTurn == true }

    package func take(_ labels: [String], text: String? = nil) {
        guard !labels.isEmpty else { return }
        let known = held.withLock { $0.labels }
        pass(labels: labels, sights: [])
        let new = labels.filter { !known.contains($0) }
        guard let text, !text.isEmpty, !new.isEmpty else { return }
        keep(text.utf8.count > Self.textLimit ? String(text.prefix(Self.textLimit)) : text, label: new.joined(separator: " or "))
    }

    package func bring(_ labels: [String], text: String) {
        let brought = call()
        brought.take(labels, text: text)
        _ = brought.close()
    }

    package func see(_ sights: [String]) {
        if !sights.isEmpty { pass(labels: [], sights: sights) }
    }

    private func pass(labels: [String], sights: [String]) {
        let onward = held.withLock { held in
            held.add(labels: labels, sights: sights)
            return isTurn || held.closed
        }
        if onward { caller?.pass(labels: labels, sights: isTurn ? [] : sights) }
    }

    private func keep(_ text: String, label: String) {
        if isTurn {
            held.withLock { held in
                held.texts.append((label, text))
                held.size += text.utf8.count
                while held.size > Self.textsLimit, held.texts.count > 1 { held.size -= held.texts.removeFirst().text.utf8.count }
            }
        }
        caller?.keep(text, label: label)
    }

    package func close(naming names: [String]? = nil) -> (labels: [String], sights: [String]) {
        let read = held.withLock { held in
            if let names { held.labels = names }
            held.closed = true
            return (held.labels, held.sights)
        }
        caller?.pass(labels: read.0, sights: caller?.isTurn == true ? [] : read.1)
        return read
    }

    package var before: [String] {
        var out = caller.flatMap { isTurn ? nil : $0.before } ?? []
        for label in held.withLock({ $0.labels }) where !out.contains(label) { out.append(label) }
        return out
    }

    package func reading(where holds: (String) -> Bool) -> String? {
        guard isTurn else { return caller?.reading(where: holds) }
        return held.withLock { $0.texts }.last { holds($0.text) }?.label
    }
}

extension Turn {
    package var wordsRead: WordsRead? {
        get { self[WordsRead.self] }
        set { self[WordsRead.self] = newValue }
    }
}
