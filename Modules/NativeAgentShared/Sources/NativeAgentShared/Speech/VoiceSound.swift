@unsafe @preconcurrency import AVFoundation
import Darwin
import Foundation
import Synchronization
// Blueprint: | `VoiceSound.swift` | What the microphone heard in one press, handed to recognition in the order it came, on iPhone and Mac: up to two minutes wait for a recognizer still getting ready, and past that the press is told |

public final class VoiceSound: Sendable {
    private static let longest = 120.0

    private struct Kept: Sendable {
        let samples: [Float]
        let rate: Double

        init?(_ buffer: AVAudioPCMBuffer) {
            guard let channel = unsafe buffer.floatChannelData?[0], buffer.frameLength > 0 else { return nil }
            samples = unsafe Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
            rate = buffer.format.sampleRate
        }

        var seconds: Double { Double(samples.count) / rate }

        func buffer() throws -> AVAudioPCMBuffer {
            guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
                  let channel = unsafe buffer.floatChannelData?[0] else {
                throw SpeechListener.Failure("The sound kept from this press could not be read.")
            }
            buffer.frameLength = AVAudioFrameCount(samples.count)
            for (index, sample) in samples.enumerated() { unsafe channel[index] = sample }
            return buffer
        }
    }

    private struct Waiting: Sendable {
        var seconds = 0.0
        var captured = 0.0
        var origin: ContinuousClock.Instant?
        var routeStart = 0.0
        var isFull = false
    }

    private let waiting = Mutex(Waiting())
    private let heard = AsyncStream.makeStream(of: Kept.self)

    public init() {}

    public func newRoute() {
        waiting.withLock {
            $0.origin = nil
            $0.routeStart = $0.captured
        }
    }

    public func exchange(_ phrases: [SpeechPassage.Phrase], stopped: ContinuousClock.Instant?, held: Bool) -> SpokenExchange {
        let last = phrases.last { $0.text.contains { $0.isLetter || $0.isNumber } }?.lastWordEnd
        let word = waiting.withLock { state -> ContinuousClock.Instant? in
            guard let last, last > state.routeStart, last <= state.captured, let origin = state.origin else { return nil }
            return origin + .seconds(last)
        }
        return SpokenExchange(lastWord: word, stopped: stopped, held: held, final: phrases.compactMap(\.finalAt).max())
    }

    public func take(_ buffer: AVAudioPCMBuffer, at time: AVAudioTime) throws -> Float {
        guard let sound = Kept(buffer) else { return 0 }
        let (isKept, isLast) = waiting.withLock { waiting in
            guard !waiting.isFull else { return (false, false) }
            if waiting.origin == nil, time.isHostTimeValid {
                let now = mach_absolute_time()
                if now >= time.hostTime {
                    let age = AVAudioTime.seconds(forHostTime: now - time.hostTime)
                    waiting.origin = ContinuousClock.now - .seconds(age + waiting.captured)
                }
            }
            waiting.captured += sound.seconds
            waiting.seconds += sound.seconds
            waiting.isFull = waiting.seconds >= Self.longest
            return (true, waiting.isFull)
        }
        if isKept { heard.continuation.yield(sound) }
        if isLast { throw SpeechListener.Failure("I can keep two minutes of what you say while speech recognition gets ready, and that was all of it.") }
        return sqrt(sound.samples.reduce(0) { $0 + $1 * $1 } / Float(sound.samples.count))
    }

    @concurrent public static func recognizer(detectsPauses: Bool, onInstalling: @escaping @Sendable (String) -> Void) async throws
        -> SpeechListener {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1) else {
            throw SpeechListener.Failure(SpeechListener.unsupported)
        }
        return try await SpeechListener.open(sourceFormat: format, detectsPauses: detectsPauses, onInstalling: onInstalling)
    }

    public func end() { heard.continuation.finish() }

    @concurrent public func hear(with listener: SpeechListener) async throws {
        for await sound in heard.stream {
            waiting.withLock { $0.seconds -= sound.seconds }
            try listener.append(sound.buffer())
        }
    }
}
