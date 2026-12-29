#if os(macOS)
import Accelerate
@unsafe @preconcurrency import AVFoundation
import CoreGraphics
import Foundation
// Blueprint: | `SoundWave.swift` | `SoundWave`: a recording or a stretch of it read once for its peak and its wave: how loud each twentieth of a second is, where it is silent and where it is clipped, on the recording’s clock |

public struct SoundWave: Sendable {
    public static let size = CGSize(width: 960, height: 320)
    private let parts: Double
    private static let quiet: Float = 0.003
    private static let full: Float = 0.999

    private struct Part: Sendable {
        var energy: Float
        var peak: Float
        var clips: Bool
    }

    public let fileSeconds: Double
    public let start: Double
    public let seconds: Double
    public let peakDBFS: Double
    public let rmsDBFS: Double
    private let heard: [Part]

    static func open(_ file: URL) throws -> (audio: AVAudioFile, seconds: Double) {
        let audio = try AVAudioFile(forReading: file), rate = audio.processingFormat.sampleRate
        guard rate > 0, rate.isFinite, audio.processingFormat.channelCount > 0, audio.length > 0 else { throw CocoaError(.fileReadCorruptFile) }
        return (audio, Double(audio.length) / rate)
    }

    @concurrent public static func read(_ file: URL, at moment: Double? = nil, interval: Range<Double>? = nil) async throws -> SoundWave {
        let (audio, length) = try open(file)
        let span: Range<Double>
        if let moment {
            guard (0...length).contains(moment) else {
                throw PartCallError(code: "no_such_moment", message: "I have \(length) seconds of sound.")
            }
            span = max(0, moment - 0.5)..<min(length, moment + 0.5)
        } else {
            span = interval ?? 0..<length
        }
        guard span.lowerBound >= 0, span.upperBound <= length, !span.isEmpty else {
            throw PartCallError(code: "bad_interval", message: "I have \(length) seconds of sound.")
        }
        let rate = audio.processingFormat.sampleRate, channels = Int(audio.processingFormat.channelCount)
        guard let step = AVAudioFrameCount(exactly: max(1, (rate / 20).rounded(.down))),
              let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: step) else { throw CocoaError(.fileReadCorruptFile) }
        guard let first = AVAudioFramePosition(exactly: (span.lowerBound * rate).rounded(.down)),
              let end = AVAudioFramePosition(exactly: (span.upperBound * rate).rounded(.up)) else { throw CocoaError(.fileReadCorruptFile) }
        let stop = min(end, audio.length)
        if first > 0 { audio.framePosition = first }
        guard audio.framePosition == first else { throw CocoaError(.fileReadCorruptFile) }
        var heard: [Part] = []
        var total = 0.0, highest: Float = 0
        var frames: AVAudioFramePosition = 0
        while frames < stop - first {
            if heard.count % 200 == 0 { try Task.checkCancellation() }
            try audio.read(into: buffer, frameCount: min(step, AVAudioFrameCount(clamping: stop - first - frames)))
            guard buffer.frameLength > 0 else { break }
            guard let samples = unsafe buffer.floatChannelData else { throw CocoaError(.fileReadCorruptFile) }
            var part = Part(energy: 0, peak: 0, clips: false)
            for channel in 0..<channels {
                let lane = unsafe UnsafeBufferPointer(start: samples[channel], count: Int(buffer.frameLength))
                let energy = unsafe vDSP.meanSquare(lane), peak = unsafe vDSP.maximumMagnitude(lane)
                guard energy.isFinite, peak.isFinite else { throw CocoaError(.fileReadCorruptFile) }
                total += Double(energy) * Double(buffer.frameLength)
                highest = max(highest, peak)
                part.energy = max(part.energy, energy)
                part.peak = max(part.peak, peak)
                if peak >= full, !part.clips {
                    var run = 0
                    for index in lane.indices {
                        run = unsafe abs(lane[index]) >= full ? run + 1 : 0
                        if run >= 3 { part.clips = true; break }
                    }
                }
            }
            frames += AVAudioFramePosition(buffer.frameLength)
            heard.append(part)
        }
        guard !heard.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        let rms = total / Double(frames) / Double(channels)
        return SoundWave(parts: rate / Double(step), fileSeconds: length, start: Double(first) / rate, seconds: Double(frames) / rate,
                         peakDBFS: 20 * log10(max(1e-9, Double(highest))), rmsDBFS: 10 * log10(max(1e-18, rms)), heard: heard)
    }

    public func look(area: CGRect, side: Int) async throws -> Sight {
        try await Sight.looked(Heard(self), at: nil, area: area, side: side)
    }

    public var loudness: [Int] {
        let count = Sight.moments(in: seconds), each = seconds / Double(count)
        return (0..<count).map { index in
            let from = clamped(Double(index) * each), part = heard[from...max(from, clamped(Double(index + 1) * each - 0.001))]
            let mean = part.reduce(0.0) { $0 + Double($1.energy) } / Double(part.count)
            return Int((10 * log10(max(1e-9, mean))).rounded())
        }
    }

    public var silent: [ClosedRange<Double>] { runs { $0.peak < Self.quiet }.filter { $0.upperBound - $0.lowerBound >= 0.5 } }
    public var clipped: [ClosedRange<Double>] { runs(joining: Int(parts)) { $0.clips } }

    private func clamped(_ at: Double) -> Int { min(heard.count - 1, max(0, Int(at * parts))) }

    private func runs(joining gap: Int = 1, _ holds: (Part) -> Bool) -> [ClosedRange<Double>] {
        var runs: [ClosedRange<Int>] = []
        for index in heard.indices where holds(heard[index]) {
            if let last = runs.last, index - last.upperBound <= gap { runs[runs.count - 1] = last.lowerBound...index }
            else { runs.append(index...index) }
        }
        return runs.map { run in
            let from = start + min(seconds, Double(run.lowerBound) / parts)
            return from...(start + min(seconds, Double(run.upperBound + 1) / parts))
        }
    }

    func picture(of area: CGRect, side: Int) throws -> CGImage {
        let part = CGSize(width: area.width * Self.size.width, height: area.height * Self.size.height), scale = CGFloat(side) / max(part.width, part.height)
        guard let context = Sight.canvas(CGSize(width: part.width * scale, height: part.height * scale), white: 0.12) else { throw Sight.undrawn }
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -area.minX * Self.size.width, y: -(1 - area.maxY) * Self.size.height)
        context.setFillColor(gray: 1, alpha: 0.85)
        let wide: CGFloat = 4, bars = Int(Self.size.width / 6), loudest = max(CGFloat(heard.lazy.map(\.peak).max() ?? 0), 0.05)
        for bar in 0..<bars {
            let from = bar * heard.count / bars, to = max(from + 1, (bar + 1) * heard.count / bars)
            let peak = CGFloat(heard[from..<min(to, heard.count)].lazy.map(\.peak).max() ?? 0) / loudest
            let tall = max(wide, peak * Self.size.height * 0.84), x = CGFloat(bar) * 6 + 1
            unsafe context.addPath(CGPath(roundedRect: CGRect(x: x, y: (Self.size.height - tall) / 2, width: wide, height: tall), cornerWidth: wide / 2,
                                   cornerHeight: wide / 2, transform: nil))
        }
        context.fillPath()
        guard let image = context.makeImage() else { throw Sight.undrawn }
        return image
    }
}

struct Heard: Seeable {
    let wave: SoundWave
    let shape: ThingShape
    let count = 1
    let unit = "sound"
    let first = 0.0

    init(_ file: URL) async throws {
        try self.init(await SoundWave.read(file))
    }

    init(_ wave: SoundWave) throws {
        self.wave = wave
        guard let shape = ThingShape(.sound, SoundWave.size, seconds: wave.seconds) else { throw Sight.undrawn }
        self.shape = shape
    }

    var moments: [Double] { [first] }
    var extent: String { unsafe String(format: "%.2f seconds", wave.seconds) }
    func holds(_ at: Double) -> Bool { at >= 0 && at <= wave.seconds }
    func name(_ at: Double) -> String { unsafe at == 0 ? "the whole wave" : String(format: "%d:%05.2f", Int(at) / 60, at.truncatingRemainder(dividingBy: 60)) }

    @concurrent func pictures(at moments: [Double], area: CGRect, side: Int) async throws -> [CGImage] {
        let picture = try wave.picture(of: area, side: side)
        return moments.map { _ in picture }
    }
}
#endif
