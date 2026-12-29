import AVFoundation
import CoreMedia
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SoundAnalysis
import Synchronization
// Blueprint: | `SoundHearing.swift` | What a file sounds like beside its words: how loud it is over the same seconds as a film's frames, where it is silent or clipped, and what macOS's own sound classifier hears in it and when |

enum SoundHearing {
    typealias Fields = [String: JSONValue]

    @concurrent static func hear(_ file: URL, look: FileSystemActions.Look?) async throws -> (Fields, SoundWave?) {
        do {
            guard try await !AVURLAsset(url: file).loadTracks(withMediaType: .audio).isEmpty else {
                return (["sound": .string("It has no sound.")], nil)
            }
        } catch is CancellationError { throw CancellationError() }
        catch { return (["sound": .string(error.localizedDescription)], nil) }
        async let words = speech(file, whole: look == nil)
        async let names = sounds(file, whole: look == nil)
        var wave: SoundWave?
        var levels: Fields = [:]
        do {
            let read = try await SoundWave.read(file, at: look?.at, interval: look?.interval)
            wave = read
            levels["seconds"] = .double(read.seconds)
            if look != nil { levels["start"] = .double(read.start) }
            levels["peak_dbfs"] = tenths(read.peakDBFS)
            levels["rms_dbfs"] = tenths(read.rmsDBFS)
            if look?.at == nil {
                let loudness = read.loudness
                levels["loudness_dbfs"] = .array(loudness.map { .int(Int64($0)) })
                levels["each_seconds"] = .double(read.seconds / Double(loudness.count))
            }
            let silent = read.silent, clipped = read.clipped
            if !silent.isEmpty { levels["silent"] = .string(spans(silent)) }
            if !clipped.isEmpty { levels["clipped"] = .string(spans(clipped)) }
        } catch is CancellationError { throw CancellationError() }
        catch { levels["levels_error"] = .string(error.localizedDescription) }
        var fields = try await words
        let labels = try await names
        if wave == nil, labels["hears"] == nil {
            let issues = [levels["levels_error"], labels["hears_error"]].compactMap { $0?.stringValue }
            fields["sound"] = .string(issues.joined(separator: " "))
        } else { fields["sound"] = .object(levels.merging(labels) { original, _ in original }) }
        return (fields, wave)
    }

    private static func speech(_ file: URL, whole: Bool) async throws -> Fields {
        guard whole else { return [:] }
        do {
            let heard = try await SpeechListener.hear(fileAt: file)
            guard let text = heard.text.trimmedNonEmpty else { return ["speech": .string("I couldn't make out any words.")] }
            return ["content": .string(text), "unsure": .array(heard.doubts.map(JSONValue.string)), "truncated": .bool(false)]
        } catch is CancellationError { throw CancellationError() }
        catch { return ["speech": .string(error.localizedDescription)] }
    }

    private static func sounds(_ file: URL, whole: Bool) async throws -> Fields {
        guard whole else { return [:] }
        do {
            let heard = try await classified(file)
            if heard.isEmpty { return [:] }
            return ["hears": .array(heard.map { .string($0.name.replacingOccurrences(of: "_", with: " ") + " " + spans($0.spans)) })]
        } catch is CancellationError { throw CancellationError() }
        catch { return ["hears_error": .string(error.localizedDescription)] }
    }

    private struct Named: Sendable {
        let name: String
        var spans: [ClosedRange<Double>]
        var length: Double { spans.reduce(0) { $0 + $1.upperBound - $1.lowerBound } }
    }

    private final class Ear: NSObject, SNResultsObserving, Sendable {
        private struct Kept {
            var named: [String: [ClosedRange<Double>]] = [:]
            var failure: String?
        }

        private let kept = Mutex(Kept())

        func request(_ request: any SNRequest, didProduce result: any SNResult) {
            guard let result = result as? SNClassificationResult else { return }
            let start = result.timeRange.start.seconds, end = result.timeRange.end.seconds
            guard start.isFinite, end.isFinite, end >= start else {
                kept.withLock { $0.failure = "I couldn't locate a sound on the recording." }
                return
            }
            let span = start...end
            kept.withLock { kept in
                for sound in result.classifications where sound.confidence >= 0.5 {
                    if let last = kept.named[sound.identifier]?.last, span.lowerBound <= last.upperBound {
                        kept.named[sound.identifier]?.removeLast()
                        kept.named[sound.identifier, default: []].append(last.lowerBound...max(last.upperBound, span.upperBound))
                    } else { kept.named[sound.identifier, default: []].append(span) }
                }
            }
        }

        func request(_ request: any SNRequest, didFailWithError error: any Error) {
            let words = error.localizedDescription
            kept.withLock { $0.failure = words }
        }

        func heard() throws -> [Named] {
            let (named, failure) = kept.withLock { ($0.named, $0.failure) }
            if let failure { throw PartCallError(code: "sound_not_classified", message: failure) }
            return named.map { Named(name: $0.key, spans: $0.value) }.sorted { ($0.length, $1.name) > ($1.length, $0.name) }
        }
    }

    private static func classified(_ file: URL) async throws -> [Named] {
        nonisolated(unsafe) let analyzer = try SNAudioFileAnalyzer(url: file)
        let ear = Ear()
        try unsafe analyzer.add(SNClassifySoundRequest(classifierIdentifier: .version1), withObserver: ear)
        _ = await withTaskCancellationHandler { await unsafe analyzer.analyze() } onCancel: { unsafe analyzer.cancelAnalysis() }
        try Task.checkCancellation()
        return try ear.heard()
    }

    private static func tenths(_ value: Double) -> JSONValue { .double((value * 10).rounded() / 10) }

    private static func spans(_ spans: [ClosedRange<Double>]) -> String {
        spans.map { clock($0.lowerBound) + "-" + clock($0.upperBound) }.joined(separator: ", ")
    }

    private static func clock(_ seconds: Double) -> String { unsafe String(format: "%d:%04.1f", Int(seconds) / 60, seconds.truncatingRemainder(dividingBy: 60)) }
}
