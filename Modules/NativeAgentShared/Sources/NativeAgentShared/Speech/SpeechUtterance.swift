import Synchronization
import Foundation
@unsafe @preconcurrency import AVFoundation

// Blueprint: | `SpeechUtterance.swift` | `SpeechUtterance`: original recognition evidence with doubts confined to untouched speech |

public struct SpeechUtterance: Codable, Hashable, Sendable {
    public struct Hypothesis: Codable, Hashable, Sendable {
        public struct Segment: Codable, Hashable, Sendable {
            public let text: String
            public let timestamp: TimeInterval
            public let duration: TimeInterval
            public let confidence: Float?
            public let alternatives: [String]
            public init(text: String, timestamp: TimeInterval, duration: TimeInterval, confidence: Float?, alternatives: [String]) {
                self.text = text; self.timestamp = timestamp; self.duration = duration
                self.confidence = confidence; self.alternatives = alternatives
            }
        }
        public let text: String
        public let segments: [Segment]
        public init(text: String, segments: [Segment]) { self.text = text; self.segments = segments }

        public var segmentRanges: [Range<Int>]? {
            let raw = segments.map(\.text).joined()
            guard raw.trimmingCharacters(in: .whitespacesAndNewlines).utf16.elementsEqual(text.utf16) else { return nil }
            let count = text.utf16.count
            var offset = -raw.prefix(while: \.isWhitespace).utf16.count
            return segments.map { segment in
                let start = min(count, max(0, offset))
                offset += segment.text.utf16.count
                return start..<min(count, max(0, offset))
            }
        }
    }
    public struct Phrase: Codable, Hashable, Sendable {
        public let text: String
        public let timestamp: TimeInterval
        public let duration: TimeInterval
        public let alternatives: [String]
        public init(text: String, timestamp: TimeInterval, duration: TimeInterval, alternatives: [String]) {
            self.text = text; self.timestamp = timestamp; self.duration = duration; self.alternatives = alternatives
        }
        fileprivate func contains(_ segment: Hypothesis.Segment) -> Bool {
            let middle = segment.timestamp + segment.duration / 2
            return middle >= timestamp && middle <= timestamp + duration
        }
    }
    public let text: String
    public var correctedText: String?
    public var correctedSegments: [Int]?
    public let isFinal: Bool
    public let hypotheses: [Hypothesis]
    public var phrases: [Phrase]?
    public var audioReference: String?

    public init(text: String, isFinal: Bool, hypotheses: [Hypothesis]) {
        self.text = text
        self.isFinal = isFinal
        self.hypotheses = hypotheses
    }

    public func evidence(audioReference: String, heading: String? = nil, beside message: String) -> String {
        let words = correctedText ?? text
        var lines = [heading ?? "[Voice message · audio: \(self.audioReference ?? audioReference)]"]
        if !message.contains(words) { lines.append("Transcript: \(words)") }
        return (lines + doubts).joined(separator: "\n")
    }

    private func edits(in segments: [Hypothesis.Segment]) -> Set<Int> {
        if let correctedSegments { return Set(correctedSegments) }
        guard let correctedText, correctedText != text else { return [] }
        guard let ranges = Hypothesis(text: text, segments: segments).segmentRanges else { return Set(segments.indices) }
        let prefix = text.commonPrefix(with: correctedText, options: .literal).utf16.count
        let suffix = zip(text.reversed(), correctedText.reversed()).prefix { $0.0 == $0.1 }.reduce(0) { $0 + $1.0.utf16.count }
        let end = text.utf16.count - min(suffix, min(text.utf16.count, correctedText.utf16.count) - prefix)
        return Set(ranges.indices.filter { ranges[$0].upperBound > prefix && ranges[$0].lowerBound < end })
    }

    public var doubts: [String] {
        var lines: [String] = []
        let segments = hypotheses.first?.segments ?? []
        let edited = edits(in: segments)
        let doubtful = Array(segments.indices.lazy.filter { (segments[$0].confidence ?? 1) < 0.5 }.prefix(24))
        let doubted = doubtful.filter { !edited.contains($0) }.map { segments[$0] }
        let unsure = doubted.map { segment in
            unsafe "\(segment.text.trimmingCharacters(in: .whitespaces)) (\(String(format: "%.2f", segment.confidence ?? 1))"
                + (segment.alternatives.isEmpty ? ")" : "; or " + segment.alternatives.prefix(3).joined(separator: ", ") + ")")
        }
        if !unsure.isEmpty { lines.append("Unsure words (confidence as reported): " + unsure.joined(separator: ", ")) }
        let uncertain = (phrases ?? []).lazy.filter { phrase in doubtful.contains { phrase.contains(segments[$0]) } }.prefix(6)
        let changed = segments.indices.filter { edited.contains($0) }.map { segments[$0] }
        for phrase in uncertain where !changed.contains(where: phrase.contains) {
            lines.append("Heard as “\(phrase.text.trimmingCharacters(in: .whitespaces))”, possibly: "
                + phrase.alternatives.prefix(2).map { "“\($0.trimmingCharacters(in: .whitespaces))”" }.joined(separator: " or "))
        }
        return lines
    }

    public final class Recording: Sendable {
        private struct Track {
            var file: AVAudioFile?
            var converter: MicrophoneConverter
        }

        private let url: URL
        private let format: AVAudioFormat
        private let track: Mutex<Track>

        public init(format: AVAudioFormat) throws {
            url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).caf")
            self.format = format
            let file = try AVAudioFile(forWriting: url, settings: format.settings,
                                       commonFormat: format.commonFormat, interleaved: format.isInterleaved)
            track = Mutex(Track(file: file, converter: MicrophoneConverter(to: format)))
        }

        public func append(_ buffer: AVAudioPCMBuffer) throws {
            try track.withLock { track in
                guard let file = track.file else { throw CocoaError(.fileWriteUnknown) }
                guard let audio = buffer.format == format ? buffer : try track.converter.convert(buffer) else { return }
                try file.write(from: audio)
            }
        }

        public func finish(utterance: SpeechUtterance) throws -> MultimodalAttachment {
            let bytes = try track.withLock { track in
                track.file = nil
                return try Data(contentsOf: url)
            }
            return MultimodalAttachment(type: "audio", base64: bytes.base64EncodedString(),
                mime: "audio/x-caf", name: "voice.caf", byteSize: bytes.count, utterance: utterance)
        }

        deinit { try? FileManager.default.removeItem(at: url) }
    }
}
