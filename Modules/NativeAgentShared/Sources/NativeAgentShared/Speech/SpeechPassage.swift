import Foundation

// Blueprint: | `SpeechPassage.swift` | What recognition heard, kept by audio range: revisable and final phrases, withdrawn words and words already taken |

public struct SpeechPassage: Sendable, Equatable {
    public struct Phrase: Sendable, Equatable {
        public let start: Double
        public let end: Double
        public fileprivate(set) var isFinal: Bool
        public let segments: [SpeechUtterance.Hypothesis.Segment]
        public let alternatives: [String]
        var lastWordEnd: Double?
        fileprivate(set) var finalAt: ContinuousClock.Instant?

        public init(start: Double, end: Double, isFinal: Bool, segments: [SpeechUtterance.Hypothesis.Segment], alternatives: [String]) {
            self.start = start
            self.end = end
            self.isFinal = isFinal
            self.segments = segments
            self.alternatives = alternatives
        }

        public var text: String { segments.map(\.text).joined() }

        fileprivate func after(_ time: Double) -> Phrase? {
            guard start < time - SpeechPassage.edge else { return self }
            let rest = segments.filter { $0.timestamp + $0.duration / 2 > time }
            guard !rest.isEmpty else { return nil }
            var tail = Phrase(start: time, end: end, isFinal: isFinal, segments: rest, alternatives: rest.count == segments.count ? alternatives : [])
            if let lastWordEnd, lastWordEnd > time { tail.lastWordEnd = lastWordEnd }
            tail.finalAt = finalAt
            return tail
        }
    }

    private static let edge = 0.001

    public private(set) var phrases: [Phrase] = []
    private var finalThrough = 0.0
    private var analyzedThrough = 0.0
    private var takenThrough = 0.0

    public init() {}

    public var isEmpty: Bool { phrases.isEmpty }
    public var words: String { Self.words(phrases) }

    public static func words(_ phrases: [Phrase]) -> String {
        phrases.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public mutating func hear(_ phrase: Phrase, finalThrough: Double) {
        if phrase.end > takenThrough + Self.edge {
            phrases.removeAll { $0.end > phrase.start + Self.edge && $0.start < phrase.end - Self.edge }
            if var fresh = phrase.after(takenThrough), !fresh.text.allSatisfy(\.isWhitespace) {
                if fresh.isFinal { fresh.finalAt = .now }
                phrases.insert(fresh, at: phrases.firstIndex { $0.start > fresh.start } ?? phrases.endIndex)
            }
        }
        settle(through: finalThrough)
    }

    public mutating func analyzed(through time: Double) { analyzedThrough = max(analyzedThrough, time) }

    private mutating func settle(through time: Double) {
        finalThrough = max(finalThrough, time)
        for index in phrases.indices where !phrases[index].isFinal && phrases[index].end <= finalThrough + Self.edge {
            phrases[index].isFinal = true
            phrases[index].finalAt = .now
        }
    }

    public mutating func finish() {
        settle(through: .infinity)
    }

    public func isSettled(through time: Double) -> Bool {
        max(finalThrough, analyzedThrough) + Self.edge >= time && !phrases.contains { !$0.isFinal && $0.start < time - Self.edge }
    }

    public mutating func take(through time: Double) -> [Phrase] {
        let taken = Array(phrases.prefix { $0.start < time - Self.edge })
        phrases.removeFirst(taken.count)
        if let end = taken.last?.end { takenThrough = max(takenThrough, end) }
        return taken
    }
}

extension SpeechUtterance {
    public init(_ phrases: [SpeechPassage.Phrase], isFinal: Bool) {
        let text = SpeechPassage.words(phrases)
        self.init(text: text, isFinal: isFinal, hypotheses: [.init(text: text, segments: phrases.flatMap(\.segments))])
        self.phrases = phrases.filter { !$0.alternatives.isEmpty }.map {
            .init(text: $0.text, timestamp: $0.start, duration: max(0, $0.end - $0.start), alternatives: $0.alternatives)
        }
    }
}
