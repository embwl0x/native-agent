import AVFoundation
import Foundation
import NativeAgentShared
import Observation
import os
// Blueprint: | `VoiceOutputController.swift` | Generation-bound native and cloud audio playback, cancellation and delegate settlement |

private enum OpenAIVoiceFailure {
    static func message(for error: Error, failureMessage: (Error, String) -> String) -> String {
        switch error {
        case MultimodalTTSError.trustDenied:
            return "OpenAI voice is not allowed in Trust Center. Nothing was read aloud."
        case MultimodalTTSError.notConfigured:
            return "OpenAI voice needs an API key in Settings → Providers → OpenAI. Nothing was read aloud."
        case MultimodalTTSError.routeHasNoSpeech:
            return "The provider Chat runs on has no cloud voice. Nothing was read aloud."
        default:
            return failureMessage(error, "read that aloud")
        }
    }
}

@Observable
@MainActor
public final class VoiceOutputController: NSObject {
    public var isSpeaking: Bool = false
    public var errorMessage: String? = nil
    public private(set) var speechOwnerID: String? = nil
    public private(set) var errorOwnerID: String? = nil

    private var synthesizer: AVSpeechSynthesizer?
    private var audioPlayer: AVAudioPlayer?
    private var pendingSynthesis: Task<(audio: Data, unread: Int), Error>?
    private var speechGeneration: Int = 0
    private let failureMessage: @Sendable (Error, String) -> String
    private let failureCause: @Sendable (Error, String) -> String

    public init(
        failureMessage: @escaping @Sendable (Error, String) -> String,
        failureCause: @escaping @Sendable (Error, String) -> String
    ) {
        self.failureMessage = failureMessage
        self.failureCause = failureCause
        super.init()
    }

    private func localSynthesizer() -> AVSpeechSynthesizer {
        if let synthesizer { return synthesizer }
        let created = AVSpeechSynthesizer()
        created.delegate = self
        synthesizer = created
        return created
    }

    public func speak(
        text: String,
        dataRoot: URL,
        policy: TrustPolicy?,
        loadPolicy: @MainActor () async throws -> TrustPolicy,
        ownerID: String? = nil
    ) async {
        if !text.isEmpty { speechGeneration &+= 1 }
        let generation = speechGeneration
        let resolution = await VoiceOutputModeSelection.resolve(policy: policy, loadPolicy: loadPolicy, failureCause: failureCause)
        guard generation == speechGeneration else { return }
        await speak(text: text, dataRoot: dataRoot, resolution: resolution, ownerID: ownerID)
    }

    public func speak(
        text: String,
        dataRoot: URL,
        resolution: VoiceOutputModeResolution,
        ownerID: String? = nil
    ) async {
        switch resolution {
        case .openAI, .localConfigured:
            guard !text.isEmpty else { return }
            guard !VoicePreference.quiet() else {
                stop()
                return
            }
            stop()
            speechGeneration &+= 1
            speechOwnerID = ownerID
            errorMessage = nil
            errorOwnerID = nil
            isSpeaking = true
            if resolution == .openAI {
                await speakOpenAI(text: text, dataRoot: dataRoot)
            } else {
                speakLocal(text: text)
            }
        case .policyUnreadable(let reason):
            stop()
            guard !text.isEmpty, !VoicePreference.quiet() else { return }
            errorMessage = "Couldn't read the voice settings, so nothing was read aloud. \(reason)"
            errorOwnerID = ownerID
        }
    }

    public func isSpeaking(ownerID: String) -> Bool {
        isSpeaking && speechOwnerID == ownerID
    }

    public func consumeError(ownerID: String) -> String? {
        guard errorOwnerID == ownerID, let errorMessage else { return nil }
        self.errorMessage = nil
        errorOwnerID = nil
        return errorMessage
    }

    public func stop() {
        speechGeneration &+= 1
        pendingSynthesis?.cancel()
        pendingSynthesis = nil
        synthesizer?.stopSpeaking(at: .immediate)
        audioPlayer?.delegate = nil
        audioPlayer?.stop()
        audioPlayer = nil
        isSpeaking = false
        speechOwnerID = nil
    }


    private func speakLocal(text: String) {
        let utterance = GenerationTaggedUtterance(string: text, generation: speechGeneration)
        let chosenVoice = VoicePreference.name()
        if let voice = VoicePreference.nativeVoice(identifier: chosenVoice) {
            utterance.voice = voice
        } else {
            let owner = speechOwnerID
            stop()
            errorMessage = """
                The read-aloud voice \"\(chosenVoice.isEmpty ? "system default" : chosenVoice)\" is not on this Mac, so nothing was read aloud. Set \
                chat.voice_name to an installed voice identifier, or leave it empty for the Mac's own voice.
                """
            errorOwnerID = owner
            return
        }
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        utterance.pitchMultiplier = 1.0
        localSynthesizer().speak(utterance)
    }

    private func speakOpenAI(text: String, dataRoot: URL) async {
        let generation = speechGeneration
        let synthesis = Task {
            try Task.checkCancellation()
            return try await SwiftOpenAITTSClient.synthesizeChat(text: text, dataRoot: dataRoot, voice: { VoicePreference.cloudVoice() })
        }
        pendingSynthesis = synthesis
        defer {
            if generation == speechGeneration { pendingSynthesis = nil }
        }
        do {
            let (audioData, unread) = try await withTaskCancellationHandler {
                try await synthesis.value
            } onCancel: {
                synthesis.cancel()
            }
            guard generation == speechGeneration else { return }
            try Task.checkCancellation()
            audioPlayer?.delegate = nil
            let player = try AVAudioPlayer(data: audioData)
            player.delegate = self
            audioPlayer = player
            guard player.play() else {
                finishPlayback(playerID: ObjectIdentifier(player), failure: "Audio playback could not start. Try reading aloud again.")
                return
            }
            isSpeaking = true
            if unread > 0 {
                errorMessage = """
                    Reading the first \(SwiftOpenAITTSClient.maxInputChars) characters aloud; the cloud voice takes no more in one request, so the last \
                    \(unread) will not be read.
                    """
                errorOwnerID = speechOwnerID
            }
        } catch {
            guard generation == speechGeneration else { return }
            if Task.isCancelled || error is CancellationError {
                stop()
                return
            }
            errorMessage = OpenAIVoiceFailure.message(for: error, failureMessage: failureMessage)
            errorOwnerID = speechOwnerID
            isSpeaking = false
            speechOwnerID = nil
        }
    }

    private func finishPlayback(playerID: ObjectIdentifier, failure: String? = nil) {
        guard audioPlayer.map(ObjectIdentifier.init) == playerID else { return }
        audioPlayer?.delegate = nil
        audioPlayer = nil
        if let failure {
            errorOwnerID = speechOwnerID
            errorMessage = failure
        }
        isSpeaking = false
        speechOwnerID = nil
    }
}
private final class GenerationTaggedUtterance: AVSpeechUtterance {
    let generation: Int
    init(string: String, generation: Int) {
        self.generation = generation
        super.init(string: string)
    }
    required init?(coder: NSCoder) {
        return nil
    }
    override func copy(with zone: NSZone? = nil) -> Any {
        let copied = GenerationTaggedUtterance(string: speechString, generation: generation)
        copied.rate = rate
        copied.pitchMultiplier = pitchMultiplier
        copied.volume = volume
        copied.voice = voice
        copied.preUtteranceDelay = preUtteranceDelay
        copied.postUtteranceDelay = postUtteranceDelay
        return copied
    }
}

extension VoiceOutputController: AVSpeechSynthesizerDelegate {
    nonisolated public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let generation = (utterance as? GenerationTaggedUtterance)?.generation
        Task { @MainActor in
            if let generation, generation != self.speechGeneration { return }
            self.isSpeaking = false
            self.speechOwnerID = nil
        }
    }

    nonisolated public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        speechSynthesizer(synthesizer, didFinish: utterance)
    }
}

extension VoiceOutputController: AVAudioPlayerDelegate {
    nonisolated public func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let playerID = ObjectIdentifier(player)
        Task { @MainActor in
            self.finishPlayback(playerID: playerID, failure: flag ? nil : "The audio couldn't be played.")
        }
    }

    nonisolated public func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        let playerID = ObjectIdentifier(player)
        if let error { Logger(subsystem: "com.nativeagent.app", category: "MultimodalTTS").error(
            "[voice] audio decode failed: \(String(describing: error), privacy: .public)") }
        Task { @MainActor in
            self.finishPlayback(playerID: playerID, failure: "The audio couldn't be played.")
        }
    }
}
