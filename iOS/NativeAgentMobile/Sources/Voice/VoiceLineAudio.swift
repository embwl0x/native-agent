import AVFoundation
import Foundation
import NativeAgentShared
// Blueprint: | `VoiceLineAudio.swift` | The phone's one audio route: a microphone with echo cancelled that checks the required activity at every start and follows the device, the answer spoken after it closes, or one reading aloud, never two at once |

private func voiceTap(_ sound: VoiceSound, onLevel: @escaping @Sendable (Float) -> Void,
                      onError: @escaping @Sendable (any Error) -> Void) -> AVAudioNodeTapBlock {
    { buffer, time in
        do { onLevel(try sound.take(buffer, at: time)) }
        catch { onError(error) }
    }
}

actor VoiceLineAudio {
    static let shared = VoiceLineAudio()
    private var engine: AVAudioEngine?
    private var sound: VoiceSound?
    private var tapped = false
    private var isActive = false
    private var reading: UUID?
    private var deviceChange: (any NSObjectProtocol)?

    func listen(into sound: VoiceSound, requiredLine: String?, onLevel: @escaping @Sendable (Float) -> Void,
                onError: @escaping @Sendable (any Error) -> Void) throws -> Date {
        closeEngine()
        reading = nil
        self.sound = sound
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP])
        try session.setAllowHapticsAndSystemSoundsDuringRecording(true)
        try session.setActive(true)
        isActive = true
        let engine = AVAudioEngine()
        self.engine = engine
        try engine.inputNode.setVoiceProcessingEnabled(true)
        let running = ObjectIdentifier(engine)
        deviceChange = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) {
            [weak self] _ in Task { await self?.changeDevice(running, requiredLine: requiredLine, onLevel: onLevel, onError: onError) }
        }
        do {
            try capture(engine, into: sound, requiredLine: requiredLine, onLevel: onLevel, onError: onError)
            return .now
        } catch {
            closeEngine()
            throw error
        }
    }

    private func capture(_ engine: AVAudioEngine, into sound: VoiceSound, requiredLine: String?,
                         onLevel: @escaping @Sendable (Float) -> Void,
                         onError: @escaping @Sendable (any Error) -> Void) throws {
        if tapped { engine.inputNode.removeTap(onBus: 0) }
        tapped = false
        let format = engine.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw SpeechListener.Failure("No usable microphone is connected.")
        }
        sound.newRoute()
        engine.inputNode.installTap(onBus: 0, bufferSize: 1024, format: format,
            block: voiceTap(sound, onLevel: onLevel, onError: onError))
        tapped = true
        engine.prepare()
        if let requiredLine, !VoiceActivity.permitsRecording(line: requiredLine) {
            throw VoicePressUnheard(reason: "The Live Activity is no longer active.")
        }
        try engine.start()
    }

    private func changeDevice(_ changed: ObjectIdentifier, requiredLine: String?,
                              onLevel: @escaping @Sendable (Float) -> Void,
                              onError: @escaping @Sendable (any Error) -> Void) {
        guard let engine, ObjectIdentifier(engine) == changed, !engine.isRunning, let sound else { return }
        do { try capture(engine, into: sound, requiredLine: requiredLine, onLevel: onLevel, onError: onError) }
        catch { onError(SpeechListener.Failure("The audio device changed and the new microphone did not open: \(error.localizedDescription)")) }
    }

    private func closeEngine() {
        if let deviceChange { NotificationCenter.default.removeObserver(deviceChange) }
        deviceChange = nil
        if tapped { engine?.inputNode.removeTap(onBus: 0) }
        tapped = false
        engine?.stop()
        engine = nil
        sound = nil
    }

    func closeMicrophone(_ sound: VoiceSound) {
        if self.sound === sound { closeEngine() }
    }

    func rest() throws {
        guard engine == nil, isActive else { return }
        isActive = false
        try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func beginReading(_ token: UUID) throws {
        guard engine == nil, !isActive else { throw SpeechListener.Failure("The voice line is open, so nothing was read aloud.") }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .spokenAudio, options: [.mixWithOthers])
        try session.setActive(true)
        reading = token
    }

    func endReading(_ token: UUID) throws {
        guard reading == token else { return }
        reading = nil
        try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    nonisolated static func tick(_ frequency: Double) throws -> AVAudioPlayer {
        let rate = 24_000
        let count = 1_440
        var data = Data()
        func ascii(_ value: String) { data.append(contentsOf: value.utf8) }
        func u16(_ value: UInt16) { var little = value.littleEndian; withUnsafeBytes(of: &little) { data.append(contentsOf: $0) } }
        func u32(_ value: UInt32) { var little = value.littleEndian; withUnsafeBytes(of: &little) { data.append(contentsOf: $0) } }
        ascii("RIFF"); u32(UInt32(36 + count * 2)); ascii("WAVEfmt ")
        u32(16); u16(1); u16(1); u32(UInt32(rate)); u32(UInt32(rate * 2)); u16(2); u16(16)
        ascii("data"); u32(UInt32(count * 2))
        for i in 0..<count {
            let envelope = sin(.pi * Double(i) / Double(count))
            let sample = Int16(1_800 * envelope * sin(2 * .pi * frequency * Double(i) / Double(rate)))
            u16(UInt16(bitPattern: sample))
        }
        return try AVAudioPlayer(data: data)
    }
}
