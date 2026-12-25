import AVFoundation
import Foundation
import NativeAgentShared
import os
// Blueprint: | `CloudPhraseSpeaker.swift` | OpenAI's voice saying one phrase at a time on this Mac: each phrase asked for whole within the provider's limit, the next ones asked for while one plays, and a phrase silenced part way kept so it can be said again |

@MainActor
final class CloudPhraseSpeaker: NSObject, PhraseSpeaker {
    struct Unplayable: LocalizedError {
        var errorDescription: String? { "The audio couldn't be played." }
    }

    private static let ahead = 400

    var onSound: (PhraseSound) -> Void = { _ in }
    private let dataRoot: URL
    private var fetched: [String: Task<Data, any Error>] = [:]
    private var saying: Task<Void, Never>?
    private var player: AVAudioPlayer?
    private var playing: ScopedWaiter?
    private var isBroken = false

    init(dataRoot: URL) {
        self.dataRoot = dataRoot
        super.init()
    }

    deinit { for fetch in fetched.values { fetch.cancel() } }

    func speak(_ phrase: String) {
        let parts = Self.parts(of: phrase)
        saying = Task { await say(parts) }
    }

    func expect(_ phrases: [String]) {
        var room = Self.ahead
        for phrase in phrases {
            guard room > 0 else { return }
            room -= phrase.count
            for part in Self.parts(of: phrase) { _ = audio(part) }
        }
    }

    func silence() {
        guard let saying else { return }
        saying.cancel()
        self.saying = nil
        stopPlaying()
        onSound(.silenced)
    }

    private func say(_ parts: [String]) async {
        do {
            for (index, part) in parts.enumerated() {
                let sound = try await audio(part).value
                try Task.checkCancellation()
                let player = try AVAudioPlayer(data: sound), done = ScopedWaiter()
                player.delegate = self
                (self.player, playing, isBroken) = (player, done, false)
                guard player.play() else { throw Unplayable() }
                if index == 0 { onSound(.began) }
                await done.park()
                try Task.checkCancellation()
                if isBroken { throw Unplayable() }
            }
            for part in parts { fetched[part] = nil }
            saying = nil
            onSound(.ended)
        } catch {
            guard !Task.isCancelled else { return }
            saying = nil
            stopPlaying()
            onSound(.failed(error))
        }
    }

    private func audio(_ part: String) -> Task<Data, any Error> {
        if let fetch = fetched[part] { return fetch }
        let fetch = Task { [dataRoot] in
            try await SwiftOpenAITTSClient.synthesizeChat(text: part, dataRoot: dataRoot, voice: { VoicePreference.cloudVoice() })
        }
        fetched[part] = fetch
        return fetch
    }

    private func stopPlaying() {
        player?.delegate = nil
        player?.stop()
        player = nil
        playing?.resume()
        playing = nil
    }

    private func finished(_ ended: ObjectIdentifier, broken: Bool) {
        guard player.map(ObjectIdentifier.init) == ended else { return }
        isBroken = broken
        stopPlaying()
    }

    private static func parts(of phrase: String) -> [String] {
        let limit = SwiftOpenAITTSClient.maxInputChars
        var rest = phrase.drop(while: \.isWhitespace), parts: [String] = []
        while rest.unicodeScalars.count > limit {
            let edge = rest.unicodeScalars.index(rest.startIndex, offsetBy: limit)
            let cut = rest[..<edge].lastIndex(where: \.isWhitespace) ?? edge
            parts.append(String(rest[..<cut]))
            rest = rest[cut...].drop(while: \.isWhitespace)
        }
        return rest.isEmpty ? parts : parts + [String(rest)]
    }
}

extension CloudPhraseSpeaker: AVAudioPlayerDelegate {
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let player = ObjectIdentifier(player)
        Task { @MainActor in self.finished(player, broken: !flag) }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
        let player = ObjectIdentifier(player)
        if let error { Logger(subsystem: "com.nativeagent.app", category: "MultimodalTTS").error(
            "[voice] audio decode failed: \(String(describing: error), privacy: .public)") }
        Task { @MainActor in self.finished(player, broken: true) }
    }
}
