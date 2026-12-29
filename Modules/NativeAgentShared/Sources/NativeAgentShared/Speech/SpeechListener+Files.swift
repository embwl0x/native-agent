@unsafe @preconcurrency import AVFoundation
import Foundation
import Speech

// Blueprint: | `SpeechListener+Files.swift` | The same recognizer on a recorded file: a voice note, an audio file or the sound of a video, whole, with its doubts |

extension SpeechListener {
    public struct NotAllowed: LocalizedError, Sendable {
        public var errorDescription: String? { "Speech Recognition is not allowed for this app." }
    }

    public static var isAllowed: Bool { SFSpeechRecognizer.authorizationStatus() == .authorized }

    public static func hear(fileAt url: URL) async throws -> SpeechUtterance {
        guard isAllowed else { throw NotAllowed() }
        let transcriber = try await recognizer(live: false) { _ in }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        return try await withTaskCancellationHandler {
            async let hearing = phrases(of: transcriber)
            do {
                let audio = try AVAudioFile(forReading: url)
                try await analyzer.start(inputAudioFile: audio, finishAfterFile: true)
            } catch {
                await analyzer.cancelAndFinishNow()
                throw error
            }
            let heard = try await hearing
            try Task.checkCancellation()
            return SpeechUtterance(heard, isFinal: true)
        } onCancel: {
            Task { await analyzer.cancelAndFinishNow() }
        }
    }

    private static func phrases(of transcriber: some PhraseTranscriber) async throws -> [SpeechPassage.Phrase] {
        var phrases: [SpeechPassage.Phrase] = []
        for try await result in transcriber.results { phrases.append(phrase(result)) }
        return phrases
    }
}
