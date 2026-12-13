import Synchronization
import Foundation
@unsafe @preconcurrency import Speech
@unsafe @preconcurrency import AVFoundation

// Blueprint: | `SpeechUtterance.swift` | `SpeechUtterance`: original recognition evidence and compact uncertainty |

public struct SpeechUtterance: Codable, Hashable, Sendable {
    public struct Hypothesis: Codable, Hashable, Sendable {
        public struct Segment: Codable, Hashable, Sendable {
            public let text: String
            public let timestamp: TimeInterval
            public let duration: TimeInterval
            public let confidence: Float
            public let alternatives: [String]
            public init(text: String, timestamp: TimeInterval, duration: TimeInterval, confidence: Float, alternatives: [String]) {
                self.text = text; self.timestamp = timestamp; self.duration = duration
                self.confidence = confidence; self.alternatives = alternatives
            }
        }
        public let text: String
        public let segments: [Segment]
        public init(text: String, segments: [Segment]) { self.text = text; self.segments = segments }
    }
    public let text: String
    public var correctedText: String?
    public var correctionReferences: [String]?
    public let isFinal: Bool
    public let hypotheses: [Hypothesis]
    public var audioReference: String?

    public init(text: String, isFinal: Bool, hypotheses: [Hypothesis]) {
        self.text = text
        self.isFinal = isFinal
        self.hypotheses = hypotheses
    }

    public init(_ result: SFSpeechRecognitionResult) {
        text = result.bestTranscription.formattedString
        isFinal = result.isFinal
        hypotheses = result.transcriptions.map { transcription in
            Hypothesis(text: transcription.formattedString, segments: transcription.segments.map {
                .init(text: $0.substring, timestamp: $0.timestamp, duration: $0.duration,
                      confidence: $0.confidence, alternatives: $0.alternativeSubstrings)
            })
        }
    }

    public var face: String { "Transcript: \(correctedText ?? text)" }

    public func evidence(audioReference: String) throws -> String {
        var lines = ["[Voice message · audio: \(self.audioReference ?? audioReference)]", face]
        if let correctedText, correctedText != text { lines.append("Recognized as: \(text)") }
        let unsure = (hypotheses.first?.segments ?? []).filter { $0.confidence > 0 && $0.confidence < 0.5 }.prefix(24).map { segment in
            "\(segment.text) (\(String(format: "%.2f", segment.confidence))"
                + (segment.alternatives.isEmpty ? ")" : "; or " + segment.alternatives.prefix(3).joined(separator: ", ") + ")")
        }
        if !unsure.isEmpty { lines.append("Unsure words (confidence as reported): " + unsure.joined(separator: ", ")) }
        return lines.joined(separator: "\n")
    }

    public final class Recording: Sendable {
        private let url: URL
        private let file: Mutex<AVAudioFile?>

        public init(format: AVAudioFormat) throws {
            url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).caf")
            file = Mutex(try AVAudioFile(forWriting: url, settings: format.settings,
                                   commonFormat: format.commonFormat, interleaved: format.isInterleaved))
        }

        public func append(_ buffer: AVAudioPCMBuffer) throws {
            try file.withLock { file in
                guard let file else { throw CocoaError(.fileWriteUnknown) }
                try file.write(from: buffer)
            }
        }

        public func finish(utterance: SpeechUtterance) throws -> MultimodalAttachment {
            let bytes = try file.withLock { file in
                file = nil
                return try Data(contentsOf: url)
            }
            return MultimodalAttachment(type: "audio", base64: bytes.base64EncodedString(),
                mime: "audio/x-caf", name: "voice.caf", byteSize: bytes.count, utterance: utterance)
        }

        deinit { try? FileManager.default.removeItem(at: url) }
    }
}
