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

    @ObservationIgnored private var reading: UUID?
    @ObservationIgnored private var starting: Task<Void, Never>?
    private var startingCue = false

    var isPlayingCue: Bool { startingCue || tone != nil || announcing != nil }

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
        if reading != nil || VoiceLine.shared.liveSince != nil { return voice.speak(phrase) }
        startReading { self.voice.speak(phrase) }
    }

    private func startReading(cue: Bool = false, play: @escaping @MainActor () throws -> Void) {
        let id = UUID()
        reading = id
        startingCue = cue
        starting = Task {
            let output = VoiceLine.shared.output
            do {
                try await VoiceLineAudio.shared.beginReading(id, mixing: output.isSpeaking)
                guard reading == id else { return await VoiceLineAudio.shared.endReading(id) }
                if output.isSpeaking && !output.stillHere { return output.stop() }
                startingCue = false
                try play()
            } catch {
                guard reading == id else { return }
                endReading()
                if cue { VoiceLine.shared.notice = .init(words: error.localizedDescription) }
                else { onSound(.failed(error)) }
            }
        }
    }

    func endReading() {
        guard let reading else { return }
        self.reading = nil
        starting?.cancel()
        starting = nil
        startingCue = false
        Task { await VoiceLineAudio.shared.endReading(reading) }
    }

    func expect(_ phrases: [String]) { voice.expect(phrases) }

    func silence() {
        silencingCue = false
        voice.silence()
        endReading()
    }

    func dismiss(_ words: String? = nil) {
        if let words, words != announcing { return }
        guard isPlayingCue else { return }
        tone?.delegate = nil
        tone?.stop()
        tone = nil
        if announcing != nil {
            announcing = nil
            silencingCue = true
            voice.silence()
        }
        endReading()
    }

    func play(_ cue: Cue) throws {
        dismiss()
        if VoiceLine.shared.liveSince != nil { try sound(cue) }
        else { startReading(cue: true) { try self.sound(cue) } }
    }

    private func sound(_ cue: Cue) throws {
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
            self.endReading()
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
        audioPlayerDidFinishPlaying(player, successfully: false)
    }
}
