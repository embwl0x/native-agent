import AVFoundation
import Foundation
// Blueprint: | `SystemPhraseSpeaker.swift` | Apple's voice saying one phrase, on iPhone and Mac, in the voice chosen for that phrase's words or not at all with the reason; a phrase that was silenced never speaks for the next |

@MainActor
public final class SystemPhraseSpeaker: NSObject, PhraseSpeaker {
    public var onSound: (PhraseSound) -> Void = { _ in }
    private let voice: @MainActor (String) throws -> AVSpeechSynthesisVoice
    private var synthesizer: AVSpeechSynthesizer?
    private var speaking: UUID?
    private var silenced: UUID?

    public init(voice: @escaping @MainActor (String) throws -> AVSpeechSynthesisVoice) {
        self.voice = voice
        super.init()
    }

    public func speak(_ phrase: String) {
        let chosen: AVSpeechSynthesisVoice
        do { chosen = try voice(phrase) } catch { return onSound(.failed(error)) }
        let speaker = synthesizer ?? AVSpeechSynthesizer()
        if synthesizer == nil {
            speaker.delegate = self
            #if os(iOS)
            speaker.usesApplicationAudioSession = true
            #endif
            synthesizer = speaker
        }
        let id = UUID(), utterance = PhraseUtterance(string: phrase, id: id)
        utterance.voice = chosen
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        speaking = id
        speaker.speak(utterance)
    }

    public func expect(_ phrases: [String]) {}

    public func silence() {
        guard let speaking else { return }
        silenced = speaking
        self.speaking = nil
        synthesizer?.stopSpeaking(at: .immediate)
    }

    private func heard(_ sound: PhraseSound, of id: UUID) {
        if id == speaking { onSound(sound) }
    }

    private func ended(_ id: UUID, cancelled: Bool) {
        if id == silenced {
            silenced = nil
            onSound(.silenced)
        } else if id == speaking {
            speaking = nil
            onSound(cancelled ? .failed(SpeechListener.Failure("The system stopped playback.")) : .ended)
        }
    }
}

private final class PhraseUtterance: AVSpeechUtterance {
    let id: UUID

    init(string: String, id: UUID) {
        self.id = id
        super.init(string: string)
    }

    required init?(coder: NSCoder) { nil }

    override func copy(with zone: NSZone? = nil) -> Any {
        let copied = PhraseUtterance(string: speechString, id: id)
        copied.rate = rate
        copied.pitchMultiplier = pitchMultiplier
        copied.volume = volume
        copied.voice = voice
        copied.preUtteranceDelay = preUtteranceDelay
        copied.postUtteranceDelay = postUtteranceDelay
        return copied
    }
}

extension SystemPhraseSpeaker: AVSpeechSynthesizerDelegate {
    nonisolated public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        guard let id = (utterance as? PhraseUtterance)?.id else { return }
        Task { @MainActor in self.heard(.began, of: id) }
    }

    nonisolated public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString characterRange: NSRange,
                                              utterance: AVSpeechUtterance) {
        guard let id = (utterance as? PhraseUtterance)?.id else { return }
        let pulse = min(1, Float(characterRange.length) / 10)
        Task { @MainActor in self.heard(.pulse(pulse), of: id) }
    }

    nonisolated public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        guard let id = (utterance as? PhraseUtterance)?.id else { return }
        Task { @MainActor in self.ended(id, cancelled: false) }
    }

    nonisolated public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        guard let id = (utterance as? PhraseUtterance)?.id else { return }
        Task { @MainActor in self.ended(id, cancelled: true) }
    }
}
