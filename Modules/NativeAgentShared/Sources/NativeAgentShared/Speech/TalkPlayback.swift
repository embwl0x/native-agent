import Foundation
import Observation
// Blueprint: | `TalkPlayback.swift` | One phrase queue on both devices. Only a completed sound counts, once per occurrence. A spoken aside can give the interrupted reading back to the queue with the same coverage as Continue reading |

@MainActor
@Observable
public final class TalkPlayback {
    public final class Pause: Equatable, Sendable {
        public let cut: HeardTo
        fileprivate let words: SpokenReading

        fileprivate init(_ cut: HeardTo, _ words: SpokenReading) {
            self.cut = cut
            self.words = words
        }

        public static func == (lhs: Pause, rhs: Pause) -> Bool { lhs === rhs }

        public func matches(_ text: String) -> Bool { cut.position?.matches(SpokenReading(text).phrases) == true }
    }

    private final class Reading {
        let run: String
        var words: SpokenReading
        var next: Int
        var prefix = 0
        var beyond = Set<Int>()
        var last: Int?
        var whole = true
        var began = false
        var growing = false
        var continuing = false
        var shared: [Int: Int] = [:]

        init(_ run: String, _ words: SpokenReading, from index: Int) {
            self.run = run
            self.words = words
            next = index
        }

        var pending: Bool { words.phrases.indices.contains(next) }

        func restore(_ position: SpokenPosition) {
            prefix = position.count
            beyond = position.completed
            last = prefix > 0 ? prefix - 1 : nil
            continuing = true
            skipHeard()
        }

        func skipHeard() {
            next = max(next, prefix)
            while beyond.contains(next) { next += 1 }
        }

        func heard(_ index: Int) {
            last = index
            beyond.insert(index)
            while beyond.remove(prefix) != nil { prefix += 1 }
            skipHeard()
        }

        func sharedSound(_ index: Int) {
            heard(index)
            last = prefix > 0 ? prefix - 1 : nil
        }

        func cut(_ byThem: Bool) -> HeardTo {
            let phrases = words.phrases
            let source = (whole && !growing || !beyond.isEmpty) ? phrases : nil
            let position = SpokenPosition(phrases.prefix(prefix), interrupted: phrases.dropFirst(prefix).first,
                                          source: source, growing: growing || !whole, beyond: beyond)
            return HeardTo(answer: run, heard: last.map { phrases[$0] } ?? "", cutIn: byThem, position: position, ordinal: last)
        }

        func share(with tail: Reading) {
            var places: [String: Int] = [:]
            for index in tail.words.phrases.indices where index >= tail.prefix && !tail.beyond.contains(index) {
                let phrase = tail.words.phrases[index]
                places[phrase] = places[phrase] == nil ? index : -1
            }
            for index in words.phrases.indices {
                guard let place = places.removeValue(forKey: words.phrases[index]), place >= 0 else { continue }
                if index < prefix || beyond.contains(index) { tail.sharedSound(place) }
                else { shared[index] = place }
            }
        }
    }

    public private(set) var isSpeaking = false
    public private(set) var pulse: Float = 0
    public private(set) var isHeld = false

    @ObservationIgnored public var onPlayable: (String) -> Void = { _ in }
    @ObservationIgnored public var onFirstSound: (String) -> Void = { _ in }
    @ObservationIgnored public var onVoiceLost: (any Error) -> Void = { _ in }
    @ObservationIgnored public var onSilenced: () -> Void = {}
    @ObservationIgnored public var onDone: () -> Void = {}
    @ObservationIgnored public var onCut: (HeardTo) -> Void = { _ in }
    @ObservationIgnored public var onProgress: ((HeardTo) -> Void)?
    @ObservationIgnored public var onFinished: (String) -> Void = { _ in }
    @ObservationIgnored private var speaker: (any PhraseSpeaker)?
    private var queue: [Reading] = []
    @ObservationIgnored private var isSaying = false
    @ObservationIgnored private var retired = false

    public init(speaker: (any PhraseSpeaker)? = nil) {
        if let speaker { use(speaker) }
    }

    public var currentRun: String? { queue.first?.run }
    public var isIdle: Bool { queue.first?.pending != true }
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
                        after position: SpokenPosition? = nil, whole: Bool = true, prior: SpokenPosition? = nil,
                        returning pause: Pause? = nil) -> Bool {
        let start = position?.count ?? 0
        guard start >= 0 else { return false }
        if queue.isEmpty { queue.append(Reading(run, SpokenReading(), from: start)) }
        guard let reading = queue.first, reading.run == run else { return false }
        let wasEmpty = !reading.pending
        guard reading.words.take(text, kept: kept, finished: finished, after: position) else { return retired }
        reading.growing = !finished
        reading.whole = whole
        if retired { reading.next = reading.words.phrases.count }
        if position != nil, !reading.continuing, !reading.words.phrases.isEmpty {
            if let prior, prior.matches(reading.words.phrases) { reading.restore(prior) }
            reading.continuing = true
        }
        if finished, whole, !retired, let pause, let mark = pause.cut.position, !reading.words.phrases.isEmpty {
            let tail = Reading(pause.cut.answer, pause.words, from: mark.count)
            tail.restore(mark)
            tail.began = true
            reading.share(with: tail)
            if tail.pending {
                queue.append(tail)
                if reading.prefix > 0 { progress(tail) }
            } else { onFinished(tail.run) }
        }
        if wasEmpty, !reading.began, reading.pending { onPlayable(run) }
        advance()
        return true
    }

    public func finishGrowing(run: String) {
        guard let reading = queue.first, reading.run == run, reading.growing else { return }
        reading.growing = false
        reading.whole = false
        advance()
    }

    public func read(_ words: SpokenReading, run: String, from position: SpokenPosition?, whole: Bool) {
        let start = position?.count ?? 0
        guard words.phrases.indices.contains(start), position?.matches(words.phrases) != false else { return }
        let reading = Reading(run, words, from: start)
        if let position { reading.restore(position) }
        reading.whole = whole
        queue.append(reading)
        advance()
    }

    private func progress(_ reading: Reading) {
        if reading.continuing, reading.prefix < reading.words.phrases.count { onProgress?(reading.cut(false)) }
    }

    private func advance() {
        while let reading = queue.first, !reading.growing, !reading.pending {
            queue.removeFirst()
            if reading.began, reading.whole, reading.prefix == reading.words.phrases.count { onFinished(reading.run) }
            else if !retired { progress(reading) }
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

    public func retire() -> Pause? {
        let pause = cut(byThem: true)
        silence()
        retired = true
        if let reading = queue.first {
            reading.began = false
            reading.continuing = true
            reading.next = reading.words.phrases.count
        }
        isHeld = false
        return pause
    }

    public func reopen() { retired = false }

    @discardableResult
    public func end(cutIn: Bool = false) -> Pause? {
        let pause = cut(byThem: cutIn)
        silence()
        queue = []
        retired = false
        isHeld = false
        return pause
    }

    private var waiting: [String] {
        guard let reading = queue.first, reading.pending else { return [] }
        return reading.words.phrases.indices.dropFirst(reading.next + 1).compactMap {
            reading.beyond.contains($0) ? nil : reading.words.phrases[$0]
        }
    }

    private func cut(byThem: Bool) -> Pause? {
        guard let reading = queue.first, reading.began else { return nil }
        let cut = reading.cut(byThem)
        onCut(cut)
        guard byThem, reading.pending, reading.whole, !reading.growing else { return nil }
        return Pause(cut, reading.words)
    }

    private func silence() {
        guard isSaying else { return }
        isSaying = false
        isSpeaking = false
        pulse = 0
        speaker?.silence()
    }

    private func speakNext() {
        guard let speaker, !isSaying, !isHeld, let reading = queue.first, reading.pending else { return }
        isSaying = true
        speaker.speak(reading.words.phrases[reading.next])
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
                if let place = reading.shared[reading.next], let tail = queue.dropFirst().first {
                    tail.sharedSound(place)
                    if tail.pending { progress(tail) }
                    else {
                        queue.remove(at: 1)
                        onFinished(tail.run)
                    }
                }
                reading.heard(reading.next)
                if reading.growing || reading.pending { progress(reading) }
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
