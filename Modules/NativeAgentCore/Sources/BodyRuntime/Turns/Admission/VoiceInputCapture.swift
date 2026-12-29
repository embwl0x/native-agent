import Foundation
import Observation
import ProviderRouting
import Speech
import Synchronization
import AVFoundation
import NativeAgentShared
// Blueprint: | `VoiceInputCapture.swift` | One Mac recording: consent, the microphone open before anything else with its sound kept (`VoiceSound`) until the recognizer is ready, the floor until a newer press takes it, live capture across audio devices with how loud it is, then final words with their clip or the real reason |

public enum VoiceInputStopResult: Equatable, Sendable {
    case final(String)
    case partial(String)
    case failed(String)

    var isFinal: Bool {
        if case .final = self { return true }
        return false
    }
}

public enum VoiceInputPermissionResult: Equatable, Sendable {
    case granted
    case speechNotDetermined
    case speechDenied
    case speechRestricted
    case microphoneNotDetermined
    case microphoneDenied
    case microphoneRestricted

    public var errorMessage: String? {
        switch self {
        case .granted:
            nil
        case .speechNotDetermined:
            """
                Speech recognition permission was not resolved, so voice input did not start. Open System Settings → Privacy & Security → Speech \
                Recognition and try again.
                """
        case .speechDenied:
            "Speech recognition permission denied. Enable it in System Settings → Privacy & Security → Speech Recognition."
        case .speechRestricted:
            "Speech recognition is restricted on this Mac, so voice input cannot start."
        case .microphoneNotDetermined:
            "Microphone permission was not resolved, so voice input did not start. Open System Settings → Privacy & Security → Microphone and try again."
        case .microphoneDenied:
            "Microphone access denied. Enable it in System Settings → Privacy & Security → Microphone."
        case .microphoneRestricted:
            "Microphone access is restricted on this Mac, so voice input cannot start."
        }
    }
}

private func recordingTap(
    sound: VoiceSound,
    recording: SpeechUtterance.Recording,
    onLoudness: @escaping @Sendable (Double) -> Void,
    onError: @escaping @Sendable (any Error) -> Void
) -> AVAudioNodeTapBlock {
    let told = Mutex(0.0)
    return { buffer, time in
        do {
            try recording.append(buffer)
            let loudness = try min(4, (Double(sound.take(buffer, at: time)).squareRoot() * 9).rounded()) / 4
            guard told.withLock({ told in defer { told = loudness }; return told != loudness }) else { return }
            onLoudness(loudness)
        } catch { onError(error) }
    }
}

@Observable
@MainActor
public final class VoiceInputCapture {
    public private(set) var hypothesis = SpeechUtterance.Hypothesis(text: "", segments: [])
    public var transcript: String { hypothesis.text }
    public private(set) var isListening = false
    public private(set) var isStopping = false
    public private(set) var errorMessage: String?
    public private(set) var loudness = 0.0
    public private(set) var attachment: MultimodalAttachment?
    @ObservationIgnored public var onYield: (@MainActor () -> Void)?
    static var exchanges: [String: SpokenExchange] = [:]

    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var deviceChange: (any NSObjectProtocol)?
    @ObservationIgnored private var sound: VoiceSound?
    @ObservationIgnored private var recognition: Task<Void, Never>?
    @ObservationIgnored private var listener: SpeechListener?
    @ObservationIgnored private var recording: SpeechUtterance.Recording?
    @ObservationIgnored private var passage = SpeechPassage()
    @ObservationIgnored private var released: ContinuousClock.Instant?
    @ObservationIgnored private var settled: ScopedWaiter?
    @ObservationIgnored private var result: VoiceInputStopResult?
    @ObservationIgnored private var generation: UInt64 = 0
    private let requestSpeechAuthorization: @MainActor () async -> SFSpeechRecognizerAuthorizationStatus
    private let failureMessage: @Sendable (any Error, String) -> String
    private let speech: @MainActor (VoiceOutputController.Microphone) -> Void
    private let onInstalling: @Sendable (String) -> Void

    public init(
        requestSpeechAuthorization: @escaping @MainActor () async -> SFSpeechRecognizerAuthorizationStatus,
        failureMessage: @escaping @Sendable (any Error, String) -> String,
        speech: @escaping @MainActor (VoiceOutputController.Microphone) -> Void,
        onInstalling: @escaping @Sendable (String) -> Void
    ) {
        self.requestSpeechAuthorization = requestSpeechAuthorization
        self.failureMessage = failureMessage
        self.speech = speech
        self.onInstalling = onInstalling
    }

    public static var isPermitted: Bool {
        SFSpeechRecognizer.authorizationStatus() == .authorized && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    public func requestPermission() async -> VoiceInputPermissionResult {
        let result = await requestSystemPermission()
        errorMessage = result.errorMessage
        return result
    }

    private func requestSystemPermission() async -> VoiceInputPermissionResult {
        let current = SFSpeechRecognizer.authorizationStatus()
        let speechStatus = current == .notDetermined ? await requestSpeechAuthorization() : current
        switch speechStatus {
        case .authorized:
            return await Self.requestMicrophoneAuthorization()
        case .notDetermined:
            return .speechNotDetermined
        case .denied:
            return .speechDenied
        case .restricted:
            return .speechRestricted
        @unknown default:
            return .speechRestricted
        }
    }

    nonisolated private static func requestMicrophoneAuthorization() async -> VoiceInputPermissionResult {
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: .audio)
        }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return .granted
        case .notDetermined:
            return .microphoneNotDetermined
        case .denied:
            return .microphoneDenied
        case .restricted:
            return .microphoneRestricted
        @unknown default:
            return .microphoneRestricted
        }
    }

    public func startListening() {
        guard settled == nil else { return }
        generation &+= 1
        let generation = self.generation
        hypothesis = .init(text: "", segments: [])
        errorMessage = nil
        attachment = nil
        result = nil
        released = nil
        passage = SpeechPassage()
        settled = ScopedWaiter()
        MicrophoneFloor.shared.take(self) { [weak self] in self?.yieldMicrophone() }
        speech(.opened)
        do {
            let engine = AVAudioEngine(), sound = VoiceSound()
            let recording = try SpeechUtterance.Recording(format: Self.inputFormat(of: engine))
            self.sound = sound
            self.recording = recording
            try openMicrophone(engine, sound: sound, recording: recording, generation: generation)
            isListening = true
            recognition = Task { [weak self, onInstalling] in
                do {
                    let listener = try await VoiceSound.recognizer(detectsPauses: false, onInstalling: onInstalling)
                    await self?.recognize(sound, with: listener, generation: generation)
                } catch { self?.fail(error, generation: generation, "What you said could not be kept.") }
            }
        } catch {
            settle(.failed((error as? SpeechListener.Failure)?.errorDescription ?? failureMessage(error, "start the microphone")))
        }
    }

    private func recognize(_ sound: VoiceSound, with listener: SpeechListener, generation: UInt64) async {
        guard generation == self.generation else { return await listener.cancel() }
        self.listener = listener
        Task { [weak self] in
            for await event in listener.events {
                guard let self else { return }
                self.receive(event, generation: generation)
            }
        }
        do {
            try await sound.hear(with: listener)
            if generation == self.generation { await listener.finish() }
        } catch { fail(error, generation: generation) }
    }

    private static func inputFormat(of engine: AVAudioEngine) throws -> AVAudioFormat {
        let format = engine.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw SpeechListener.Failure("No usable microphone input route was found.")
        }
        return format
    }

    private func openMicrophone(_ engine: AVAudioEngine, sound: VoiceSound, recording: SpeechUtterance.Recording,
                                generation: UInt64) throws {
        let format = try Self.inputFormat(of: engine)
        sound.newRoute()
        engine.inputNode.installTap(onBus: 0, bufferSize: 1024, format: format,
            block: recordingTap(sound: sound, recording: recording, onLoudness: { [weak self] loudness in
                Task { @MainActor [weak self] in
                    guard let self, generation == self.generation, isListening, !isStopping else { return }
                    self.loudness = loudness
                }
            }, onError: { [weak self] error in
                Task { @MainActor [weak self] in self?.fail(error, generation: generation) }
            }))
        self.engine = engine
        deviceChange = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
            Task { @MainActor [weak self] in self?.changeDevice(sound: sound, recording: recording, generation: generation) }
        }
        try engine.start()
    }

    private func changeDevice(sound: VoiceSound, recording: SpeechUtterance.Recording, generation: UInt64) {
        guard generation == self.generation, isListening, !isStopping, engine?.isRunning == false else { return }
        closeMicrophone()
        do { try openMicrophone(AVAudioEngine(), sound: sound, recording: recording, generation: generation) }
        catch {
            errorMessage = "The audio device changed and the new microphone did not open, so the recording ended there."
            hearOut()
        }
    }

    public func stopListeningResult(releasedAt: ContinuousClock.Instant = .now) async -> VoiceInputStopResult {
        if let settled {
            hearOut(at: releasedAt)
            await settled.park()
        }
        if let result, case .final = result { return result }
        if Task.isCancelled { return .partial("") }
        return result ?? .failed("Voice recognition ended without its final words.")
    }

    private func hearOut(at release: ContinuousClock.Instant = .now) {
        guard !isStopping else { return }
        released = release
        isStopping = true
        closeMicrophone()
        sound?.end()
    }

    private func yieldMicrophone() {
        hearOut()
        onYield?()
    }

    public func discardListening() {
        settle(.partial(""))
        hypothesis = .init(text: "", segments: [])
        attachment = nil
    }

    private func receive(_ event: SpeechListener.Event, generation: UInt64) {
        guard generation == self.generation else { return }
        switch event {
        case .heard(let phrase, let finalThrough):
            passage.hear(phrase, finalThrough: finalThrough)
            let words = passage.words
            hypothesis = .init(text: words, segments: passage.phrases.flatMap(\.segments))
        case .finished:
            passage.finish()
            settle(errorMessage.map(VoiceInputStopResult.failed) ?? .final(transcript))
        case .failed(let error): fail(error, generation: generation)
        case .sound, .analyzed: break
        }
    }

    private func fail(_ error: any Error, generation: UInt64, _ loss: String? = nil) {
        guard generation == self.generation, settled != nil else { return }
        let reason = (error as? SpeechListener.Failure)?.errorDescription ?? failureMessage(error, "hear that")
        settle(.failed([reason, loss].compactMap { $0 }.joined(separator: " ")))
    }

    private func settle(_ outcome: VoiceInputStopResult) {
        guard let settled else { return }
        let exchange = outcome.isFinal ? sound?.exchange(passage.phrases, stopped: released, held: true) : nil
        generation &+= 1
        closeMicrophone()
        sound?.end()
        sound = nil
        recognition?.cancel()
        recognition = nil
        if let listener { Task { await listener.cancel() } }
        listener = nil
        var outcome = outcome
        if let recording, !passage.isEmpty {
            do {
                let recorded = try recording.finish(utterance: SpeechUtterance(passage.phrases, isFinal: outcome.isFinal))
                attachment = recorded
                Self.exchanges[recorded.id] = exchange
            } catch { outcome = .failed("Couldn't retain voice audio: \(error.localizedDescription)") }
        }
        recording = nil
        if case .failed(let message) = outcome { errorMessage = message }
        result = outcome
        isListening = false
        isStopping = false
        self.settled = nil
        if MicrophoneFloor.shared.release(self) {
            let clip = outcome.isFinal && !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? attachment?.id : nil
            speech(.closed(clip))
        }
        settled.resume()
    }

    private func closeMicrophone() {
        if let deviceChange { NotificationCenter.default.removeObserver(deviceChange) }
        deviceChange = nil
        loudness = 0
        guard let engine else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        self.engine = nil
    }
}
