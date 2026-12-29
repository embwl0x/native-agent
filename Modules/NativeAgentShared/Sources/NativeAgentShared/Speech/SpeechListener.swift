@unsafe @preconcurrency import AVFoundation
import CoreMedia
import Foundation
import Speech
import Synchronization

// Blueprint: | `SpeechListener.swift` | The one on-device recognizer, for every microphone and file on iPhone and Mac: Apple's transcriber for the user's language and its installation, audio ranges, revised and final phrases, and where speech starts and stops |

protocol PhraseTranscriber: SpeechModule where Self.Result: TranscribedPhrase {}

protocol TranscribedPhrase: SpeechModuleResult {
    var text: AttributedString { get }
    var alternatives: [AttributedString] { get }
}

extension SpeechTranscriber: PhraseTranscriber {}
extension SpeechTranscriber.Result: TranscribedPhrase {}
extension DictationTranscriber: PhraseTranscriber {}
extension DictationTranscriber.Result: TranscribedPhrase {}

public actor SpeechListener {
    public enum Event: Sendable {
        case heard(SpeechPassage.Phrase, finalThrough: Double)
        case sound(Bool, at: Double)
        case analyzed(through: Double)
        case finished
        case failed(any Error)
    }

    public struct Failure: LocalizedError, Sendable {
        public let errorDescription: String?
        public init(_ detail: String) { errorDescription = detail }
    }

    public static let unsupported = """
        On-device speech recognition is not available for this device and language. Type instead, or choose a supported language in the system's \
        Language & Region settings.
        """

    public nonisolated let events: AsyncStream<Event>
    private nonisolated let report: AsyncStream<Event>.Continuation
    private nonisolated let audio: AsyncStream<AnalyzerInput>
    private nonisolated let feed: AsyncStream<AnalyzerInput>.Continuation
    private nonisolated let converter: Mutex<MicrophoneConverter>
    private nonisolated let format: AVAudioFormat
    private let analyzer: SpeechAnalyzer
    private let transcriber: any PhraseTranscriber
    private let detector: SpeechDetector?
    private var reading: [Task<Void, Never>] = []
    private var sounding = false
    private var closed = false
    private var finishing = false

    static func recognizer(live: Bool, onInstalling: @Sendable (String) -> Void) async throws -> any PhraseTranscriber {
        for language in Locale.preferredLanguages {
            guard let (locale, transcriber) = await ear(for: Locale(identifier: language), live: live) else { continue }
            if let installation = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                onInstalling(Locale.current.localizedString(forIdentifier: locale.identifier) ?? locale.identifier)
                try await installation.downloadAndInstall()
            }
            return transcriber
        }
        throw Failure(unsupported)
    }

    private static func ear(for language: Locale, live: Bool) async -> (Locale, any PhraseTranscriber)? {
        if SpeechTranscriber.isAvailable, let known = await SpeechTranscriber.supportedLocale(equivalentTo: language) {
            return (known, SpeechTranscriber(locale: known, transcriptionOptions: [],
                reportingOptions: live ? [.volatileResults, .alternativeTranscriptions] : [.alternativeTranscriptions],
                attributeOptions: [.audioTimeRange, .transcriptionConfidence]))
        }
        guard let known = await DictationTranscriber.supportedLocale(equivalentTo: language) else { return nil }
        return (known, DictationTranscriber(locale: known, contentHints: [], transcriptionOptions: [.punctuation],
            reportingOptions: live ? [.volatileResults, .alternativeTranscriptions] : [.alternativeTranscriptions],
            attributeOptions: [.audioTimeRange, .transcriptionConfidence]))
    }

    public static func open(sourceFormat: AVAudioFormat, detectsPauses: Bool,
                            onInstalling: @Sendable (String) -> Void) async throws -> SpeechListener {
        let transcriber = try await recognizer(live: true, onInstalling: onInstalling)
        let detector = detectsPauses ? SpeechDetector(detectionOptions: .init(sensitivityLevel: .medium), reportResults: true) : nil
        var modules: [any SpeechModule] = [transcriber]
        if let detector { modules.append(detector) }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: modules, considering: sourceFormat) else {
            throw Failure("The microphone format cannot be used for on-device speech.")
        }
        let analyzer = SpeechAnalyzer(modules: modules)
        let listener = SpeechListener(analyzer: analyzer, transcriber: transcriber, detector: detector, format: format)
        do { try await listener.start() }
        catch {
            await listener.cancel()
            throw error
        }
        return listener
    }

    private init(analyzer: SpeechAnalyzer, transcriber: any PhraseTranscriber, detector: SpeechDetector?,
                 format: AVAudioFormat) {
        converter = Mutex(MicrophoneConverter(to: format))
        let reports = AsyncStream.makeStream(of: Event.self)
        events = reports.stream
        report = reports.continuation
        let inputs = AsyncStream.makeStream(of: AnalyzerInput.self)
        audio = inputs.stream
        feed = inputs.continuation
        self.analyzer = analyzer
        self.transcriber = transcriber
        self.detector = detector
        self.format = format
    }

    private func start() async throws {
        reading = [Task { await readWords(of: transcriber) }]
        if let detector { reading.append(Task { await readSound(detector) }) }
        try await analyzer.prepareToAnalyze(in: format)
        try await analyzer.start(inputSequence: audio)
    }

    public nonisolated func append(_ source: AVAudioPCMBuffer) throws {
        try converter.withLock { converter in
            guard let converted = try converter.convert(source) else { return }
            feed.yield(AnalyzerInput(buffer: converted))
        }
    }

    public func finish() async {
        guard !closed, !finishing else { return }
        finishing = true
        feed.finish()
        do { try await analyzer.finalizeAndFinishThroughEndOfInput() }
        catch { fail(error) }
    }

    public func cancel() async {
        guard !closed else { return }
        close()
        await analyzer.cancelAndFinishNow()
    }

    private func close() {
        closed = true
        feed.finish()
        report.finish()
        for task in reading { task.cancel() }
    }

    private func fail(_ error: any Error) {
        guard !closed else { return }
        let detail = error as NSError
        NSLog("[Speech] recognition stopped: %@ %ld", detail.domain, detail.code)
        report.yield(.failed(error))
        close()
        Task { [analyzer] in await analyzer.cancelAndFinishNow() }
    }

    private func readWords(of transcriber: some PhraseTranscriber) async {
        do {
            for try await result in transcriber.results {
                report.yield(.heard(Self.phrase(result), finalThrough: Self.seconds(result.resultsFinalizationTime)))
            }
            guard !closed else { return }
            guard finishing else { return fail(Failure("On-device speech recognition ended.")) }
            report.yield(.finished)
            close()
        } catch { fail(error) }
    }

    private func readSound(_ detector: SpeechDetector) async {
        do {
            for try await result in detector.results where result.speechDetected != sounding {
                sounding = result.speechDetected
                let at = result.range.end
                report.yield(.sound(sounding, at: Self.seconds(at)))
                if !sounding { reading.append(Task { await hearOut(through: at) }) }
            }
            if !finishing { fail(Failure("Speech detection ended.")) }
        } catch { fail(error) }
    }

    public func hearOut(through seconds: Double) async {
        await hearOut(through: CMTime(seconds: seconds, preferredTimescale: CMTimeScale(format.sampleRate)))
    }

    private func hearOut(through time: CMTime) async {
        do {
            try await analyzer.finalize(through: time)
            if !closed { report.yield(.analyzed(through: Self.seconds(time))) }
        } catch { if !finishing { fail(error) } }
    }

    private static func seconds(_ time: CMTime) -> Double {
        time.seconds.isNaN ? 0 : time.seconds
    }

    static func phrase(_ result: some TranscribedPhrase) -> SpeechPassage.Phrase {
        let text = result.text
        var lastWordEnd: Double?
        let segments: [SpeechUtterance.Hypothesis.Segment] = text.runs.map { run in
            let words = String(text[run.range].characters)
            let timed = run[AttributeScopes.SpeechAttributes.TimeRangeAttribute.self]
            if words.contains(where: { $0.isLetter || $0.isNumber }) {
                lastWordEnd = timed.flatMap { $0.duration.seconds > 0 ? $0.end.seconds : nil }
            }
            let range = timed ?? result.range
            return .init(text: words, timestamp: seconds(range.start), duration: seconds(range.duration),
                confidence: run[AttributeScopes.SpeechAttributes.ConfidenceAttribute.self].map { Float($0) }, alternatives: [])
        }
        let best = String(text.characters)
        let alternatives = result.alternatives.map { String($0.characters) }.filter { $0 != best && !$0.isEmpty }
        var phrase = SpeechPassage.Phrase(start: seconds(result.range.start), end: seconds(result.range.end), isFinal: result.isFinal,
                                          segments: segments, alternatives: alternatives)
        phrase.lastWordEnd = lastWordEnd
        return phrase
    }
}
