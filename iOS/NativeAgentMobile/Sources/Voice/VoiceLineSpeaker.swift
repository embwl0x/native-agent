import AVFoundation
import Foundation
import NativeAgentShared
import Observation
// Blueprint: | `VoiceLineSpeaker.swift` | One phone speaker for answers and brief local sounds, with only the answer's events reaching the phrase queue |

@MainActor @Observable
final class VoiceLineSpeaker: NSObject, PhraseSpeaker, AVAudioPlayerDelegate {
    enum Cue: Equatable {
        case ready, saved, taken, released
        case words(String)
    }

    @ObservationIgnored var onSound: (PhraseSound) -> Void = { _ in }
    @ObservationIgnored var onFailure: (any Error) -> Void = { _ in }
    private let voice = SystemPhraseSpeaker { _ in try MobileReplyVoice.chosen() }
    private var tone: AVAudioPlayer?
    private var announcing: String?
    @ObservationIgnored private var silencingCue = false

    var isPlayingCue: Bool { tone != nil || announcing != nil }

    override init() {
        super.init()
        voice.onSound = { [weak self] sound in
            guard let self else { return }
            if case .silenced = sound, silencingCue {
                silencingCue = false
                return
            }
            guard announcing != nil else { return onSound(sound) }
            switch sound {
            case .failed(let error):
                announcing = nil
                onFailure(error)
            case .ended: announcing = nil
            case .began, .pulse, .silenced: break
            }
        }
    }

    func speak(_ phrase: String) {
        dismiss()
        voice.speak(phrase)
    }

    func expect(_ phrases: [String]) { voice.expect(phrases) }

    func silence() {
        silencingCue = false
        voice.silence()
    }

    func dismiss(_ words: String? = nil) {
        if let words, words != announcing { return }
        tone?.delegate = nil
        tone?.stop()
        tone = nil
        if announcing != nil {
            announcing = nil
            silencingCue = true
            voice.silence()
        }
    }

    func play(_ cue: Cue) throws {
        dismiss()
        let session = AVAudioSession.sharedInstance()
        guard !session.currentRoute.outputs.isEmpty, session.outputNumberOfChannels > 0, session.outputVolume > 0 else {
            throw SpeechListener.Failure("I can’t play sounds on this audio route.")
        }
        let frequency: Double
        switch cue {
        case .ready: frequency = 540
        case .saved: frequency = 660
        case .taken: frequency = 880
        case .released: frequency = 390
        case .words(let text):
            announcing = text
            voice.speak(text)
            return
        }
        let player = try VoiceLineAudio.tick(frequency)
        player.delegate = self
        guard player.play() else { throw SpeechListener.Failure("I couldn’t play the voice line sound.") }
        tone = player
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let id = ObjectIdentifier(player)
        Task { @MainActor in
            guard self.tone.map(ObjectIdentifier.init) == id else { return }
            self.tone = nil
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
        audioPlayerDidFinishPlaying(player, successfully: false)
    }
}
