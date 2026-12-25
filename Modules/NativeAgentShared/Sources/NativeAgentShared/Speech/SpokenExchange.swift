import Foundation
// Blueprint: | `SpokenExchange.swift` | One device's clock from the last timed word through playback start, keeping only measured intervals for the receipt |

public struct SpokenExchange: Hashable, Sendable {
    private let lastWord: ContinuousClock.Instant?
    private let stopped: ContinuousClock.Instant?
    private let held: Bool
    private let final: ContinuousClock.Instant?
    public var microphoneReady: Duration?
    public var silenced: Duration?
    public var saved: ContinuousClock.Instant?
    public var sent: ContinuousClock.Instant?
    public var received: ContinuousClock.Instant?
    public var reply: ContinuousClock.Instant?
    public var playable: ContinuousClock.Instant?
    public var sound: ContinuousClock.Instant?

    init(lastWord: ContinuousClock.Instant?, stopped: ContinuousClock.Instant?, held: Bool, final: ContinuousClock.Instant?) {
        self.lastWord = lastWord
        self.stopped = stopped
        self.held = held
        self.final = final
    }

    public var parts: [(String, Duration?)] {
        func span(_ start: ContinuousClock.Instant?, _ end: ContinuousClock.Instant?) -> Duration? {
            guard let start, let end, end >= start else { return nil }
            return start.duration(to: end)
        }
        return [
            ("mic ready", microphoneReady),
            (held ? "last word to release" : "last word to pause", span(lastWord, stopped)),
            (held ? "release to final words" : "pause to final words", span(stopped, final)),
            ("last word to final words", span(lastWord, final)),
            ("final words to save", span(final, saved)),
            ("final words to send", span(final, sent)),
            ("Mac received", span(sent, received)),
            ("send to reply", span(sent, reply)),
            ("reply to playable", span(reply, playable)),
            ("playable to first sound", span(playable, sound)),
            ("reply to first sound", span(reply, sound)),
            ("last word to first sound", span(lastWord, sound)),
            ("silenced", silenced)
        ]
    }

    public var milliseconds: [String: Double] {
        Dictionary(uniqueKeysWithValues: parts.compactMap { name, elapsed in
            elapsed.map { (name, ($0 / .milliseconds(1)).rounded()) }
        })
    }
}
