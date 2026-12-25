import Foundation
import Observation
// Blueprint: | `TalkPlayback.swift` | Answers spoken as they grow, one phrase at a time, on iPhone and Mac: silenced at a sound, resumed at the interrupted phrase, retired by words, and where an answer was cut short said once with the last phrase heard whole (`HeardTo`) |

@MainActor
@Observable
public final class TalkPlayback {
    private final class Reading {
        let run: String
        var words: SpokenReading
        var next: Int
        var lastHeard: String?
        var whole = true
        var began = false
        var growing = false

        init(_ run: String, _ words: SpokenReading, from index: Int) {
            self.run = run
            self.words = words
            next = index
        }

        var remaining: ArraySlice<String> { words.phrases.dropFirst(next) }
    }

    public private(set) var isSpeaking = false
    public private(set) var pulse: Float = 0
    public private(set) var isHeld = false

    @ObservationIgnored public var onPlayable: (String) -> Void = { _ in }
    @ObservationIgnored public var onFirstSound: (String) -> Void = { _ in }
    @ObservationIgnored public var onVoiceLost: (any Error) -> Void = { _ in }
    @ObservationIgnored public var onSilenced: () -> Void = {}
    @ObservationIgnored public var onDone: () -> Void = {}
    @ObservationIgnored public var onCut: (HeardTo, SpokenPosition) -> Void = { _, _ in }
    @ObservationIgnored public var onFinished: (String) -> Void = { _ in }
    @ObservationIgnored private var speaker: (any PhraseSpeaker)?
    @ObservationIgnored private var queue: [Reading] = []
    @ObservationIgnored private var isSaying = false
    @ObservationIgnored private var retired = false

    public init(speaker: (any PhraseSpeaker)? = nil) {
        if let speaker { use(speaker) }
    }

    public var isIdle: Bool { queue.first?.remaining.isEmpty != false }
    public var isGrowing: Bool { queue.first?.growing == true }

    public func use(_ speaker: any PhraseSpeaker) {
        if speaker !== self.speaker {
            silence()
            self.speaker = speaker
            speaker.onSound = { [weak self, weak speaker] sound in
                guard let self, let speaker, self.speaker === speaker else { return }
                self.receive(sound)
            }
        }
        speakNext()
    }

    public func receive(run: String, text: String, kept: SpokenBoundary? = nil, finished: Bool,
                        after position: SpokenPosition? = nil, whole: Bool = true) -> Bool {
        let start = position?.count ?? 0
        guard start >= 0 else { return false }
        if queue.isEmpty { queue.append(Reading(run, SpokenReading(), from: start)) }
        guard let reading = queue.first, reading.run == run else { return false }
        let wasEmpty = reading.remaining.isEmpty
        guard reading.words.take(text, kept: kept, finished: finished, after: position) else { return retired }
        reading.growing = !finished
        reading.whole = whole
        if retired { reading.next = reading.words.phrases.count }
        if wasEmpty, !reading.began, !reading.remaining.isEmpty { onPlayable(run) }
        advance()
        return true
    }

    public func finishGrowing(run: String) {
        guard let reading = queue.first, reading.run == run, reading.growing else { return }
        reading.growing = false
        reading.whole = false
        advance()
    }

    public func read(_ words: SpokenReading, run: String, from start: Int, heard: String?, whole: Bool) {
        guard words.phrases.indices.contains(start) else { return }
        let reading = Reading(run, words, from: start)
        reading.lastHeard = heard
        reading.whole = whole
        queue.append(reading)
        advance()
    }

    private func advance() {
        if let reading = queue.first, !reading.growing, reading.remaining.isEmpty {
            queue.removeFirst()
            if reading.began, reading.whole { onFinished(reading.run) }
        }
        if isSaying { speaker?.expect(waiting) } else { speakNext() }
    }

    public func hold() {
        guard !isHeld else { return }
        isHeld = true
        silence()
    }

    public func resume() {
        guard isHeld else { return }
        isHeld = false
        speakNext()
    }

    public func retire() {
        cut(byThem: true)
        silence()
        retired = true
        if let reading = queue.first {
            reading.began = false
            reading.next = reading.words.phrases.count
        }
        isHeld = false
    }

    public func reopen() { retired = false }

    public func end(cutIn: Bool = false) {
        cut(byThem: cutIn)
        silence()
        queue = []
        retired = false
        isHeld = false
    }

    private var waiting: [String] { queue.first.map { Array($0.remaining.dropFirst()) } ?? [] }

    private func cut(byThem: Bool) {
        guard let reading = queue.first, reading.began else { return }
        let prefix = reading.words.phrases.prefix(reading.next)
        onCut(HeardTo(answer: reading.run, heard: reading.lastHeard ?? "", cutIn: byThem),
              SpokenPosition(prefix, interrupted: reading.remaining.first))
    }

    private func silence() {
        guard isSaying else { return }
        isSaying = false
        isSpeaking = false
        pulse = 0
        speaker?.silence()
    }

    private func speakNext() {
        guard let speaker, !isSaying, !isHeld, let next = queue.first?.remaining.first else { return }
        isSaying = true
        speaker.speak(next)
        if isSaying { speaker.expect(waiting) }
    }

    private func receive(_ sound: PhraseSound) {
        switch sound {
        case .silenced: onSilenced()
        case _ where !isSaying: break
        case .began:
            guard let reading = queue.first else { return }
            isSpeaking = true
            if !reading.began {
                reading.began = true
                onFirstSound(reading.run)
            }
        case .pulse(let value): pulse = value
        case .ended:
            isSaying = false
            if let reading = queue.first {
                reading.lastHeard = reading.remaining.first
                reading.next += 1
            }
            advance()
            guard isIdle else { return }
            isSpeaking = false
            pulse = 0
            onDone()
        case .failed(let error):
            end()
            onVoiceLost(error)
            onDone()
        }
    }
}
