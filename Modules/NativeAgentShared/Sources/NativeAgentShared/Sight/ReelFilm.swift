#if os(macOS)
import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
// Blueprint: | `ReelFilm.swift` | `ReelFilm`: a reel as one film AVFoundation plays without a render: its takes put behind each other in a composition that holds only where each file is and which seconds of it, one instruction for a place, sounds laid under them at their levels, how long each is heard, and a word for each take that is missing or can't be read; the same film gives its frames and writes itself out |

public struct ReelFilm: Sendable {
    public struct Empty: LocalizedError { public var errorDescription: String? { "This film has no places yet." } }
    public struct Unheard: LocalizedError {
        let sounds: [String]
        public var errorDescription: String? { "The film would leave without its sound. " + sounds.joined(separator: ". ") + "." }
    }

    static let usualSize = CGSize(width: 1920, height: 1080)

    public let reel: Reel
    public let places: [Reel.Place]
    public var seconds: Double { places.last?.end ?? 0 }
    public func place(at moment: Double) -> Reel.Place? { Reel.place(at: moment, in: places) }
    public let size: CGSize
    public let notes: [String: String]
    public let lengths: [String: Double]
    let unheard: [String]
    let film: Built

    struct Built: @unchecked Sendable {
        let pictures: AVComposition
        let video: AVVideoComposition
        let mix: AVAudioMix
    }

    private struct Opened {
        var film: AVAssetTrack?
        var sound: AVAssetTrack?
        var filmRange = CMTimeRange.zero
        var soundRange = CMTimeRange.zero
        var size = CGSize.zero
        var turned = CGAffineTransform.identity
        var rate: Float = 0
        var isStill = false
        var wrong: String?

        func heard(from: CMTime, for length: CMTime) -> (range: CMTimeRange, after: CMTime)? {
            let window = CMTimeRange(start: (film == nil ? soundRange : filmRange).start + from, duration: length)
            let range = window.intersection(soundRange)
            return range.duration > .zero ? (range, range.start - window.start) : nil
        }
    }

    @concurrent public static func made(_ reel: Reel, takes: [String: URL], names: [String: String] = [:]) async throws -> ReelFilm {
        let places = reel.places
        guard let last = places.last else { throw Empty() }
        let sounds = reel.sounds
        let sources = Reel.takes(places, sounds)
        let media = await reached(sources.compactMap { takes[$0.address] })
        var opened: [Reel.Take: Opened] = [:]
        for take in sources {
            try Task.checkCancellation()
            opened[take] = await open(takes[take.address], media)
        }
        let first = places.lazy.compactMap(\.take).compactMap { opened[$0] }.first { $0.film != nil }
        let size = first.map { even($0.size) } ?? usualSize
        let rate = first.flatMap { $0.rate.isFinite && $0.rate >= 1 ? min($0.rate, 60) : nil } ?? 24
        let ground = AVURLAsset(url: try await ReelGround.file())
        guard let dark = try await ground.loadTracks(withMediaType: .video).first else { throw Sight.undrawn }
        let darkness = CMTimeRange(start: .zero, duration: try await dark.load(.timeRange).duration)

        let whole = AVMutableComposition(), sheets = ReelSheets(size: size)
        guard let under = whole.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let films = whole.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw Sight.undrawn }
        var instructions: [ReelInstruction] = [], notes: [String: String] = [:], lengths: [String: Double] = [:], unheard: [String] = []
        var voices: AVMutableCompositionTrack?, levels: [CMPersistentTrackID: AVMutableAudioMixInputParameters] = [:]

        func called(_ id: String, _ words: String, _ take: Reel.Take) -> String {
            let words = PartFace.oneLine(words, limit: 60)
            if !words.isEmpty { return "\u{201C}\(words)\u{201D} (\(id))" }
            let file = names[take.address] ?? takes[take.address]?.lastPathComponent ?? take.address
            return "\(PartFace.oneLine(file, limit: 120)) (\(id))"
        }

        func hear(_ sound: AVAssetTrack, _ range: CMTimeRange, on track: AVMutableCompositionTrack, at start: CMTime, level: Double) throws {
            try track.insertTimeRange(range, of: sound, at: start)
            let heard = levels[track.trackID] ?? AVMutableAudioMixInputParameters(track: track)
            heard.setVolume(Float(level), at: start)
            levels[track.trackID] = heard
        }

        for place in places {
            let start = time(place.at), end = time(place.end), length = end - start
            try under.insertTimeRange(darkness, of: dark, at: start)
            under.scaleTimeRange(CMTimeRange(start: start, duration: darkness.duration), toDuration: length)
            var filled = CMTime.zero, note: String?, held: ReelSheets.Sheet?
            let url = place.take.flatMap { takes[$0.address] }
            if let take = place.take, let seen = opened[take] {
                note = seen.wrong
                let from = time(place.begins)
                if let film = seen.film {
                    let left = seen.filmRange.duration - from, shown = min(left, length)
                    if shown > .zero {
                        do {
                            try films.insertTimeRange(CMTimeRange(start: seen.filmRange.start + from, duration: shown), of: film, at: start)
                            instructions.append(ReelInstruction(.init(start: start, duration: shown), .film(films.trackID, seen.turned), sheets))
                            filled = shown
                        } catch { note = "its film can\u{2019}t be read" }
                        if filled > .zero, filled < length, let url {
                            held = .still(url, at: max(0, (from + shown).seconds - 0.1), or: place.words)
                        }
                    } else { note = "it starts after its take ends" }
                } else if seen.isStill, let url { held = .still(url, at: nil, or: place.words) }
                if let sound = seen.sound, place.level > 0, let heard = seen.heard(from: from, for: length) {
                    do {
                        guard let track = voices ?? whole.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw Sight.undrawn }
                        voices = track
                        try hear(sound, heard.range, on: track, at: start + heard.after, level: place.level)
                    } catch {
                        note = note ?? "its sound can\u{2019}t be read"
                        unheard.append(called(place.id, place.words, take) + ": its sound can\u{2019}t be read")
                    }
                }
            }
            if filled < length {
                instructions.append(ReelInstruction(.init(start: start + filled, duration: length - filled),
                                                    .drawn(under.trackID, held ?? .card(place.words, note: note)), sheets))
            }
            notes[place.id] = note
        }

        let end = time(last.end)
        var lanes: [(track: AVMutableCompositionTrack, end: CMTime)] = []
        for sound in sounds.sorted(by: { $0.at < $1.at }) {
            guard let take = sound.take, let seen = opened[take] else { notes[sound.id] = "it names no piece"; continue }
            guard let track = seen.sound else {
                let wrong = seen.wrong ?? "there is no sound in it"
                notes[sound.id] = wrong
                unheard.append(called(sound.id, sound.words, take) + ": " + wrong)
                continue
            }
            let begins = time(sound.at)
            guard let heard = seen.heard(from: time(sound.begins), for: min(sound.seconds.map(time) ?? .positiveInfinity, max(end - begins, .zero))) else {
                notes[sound.id] = begins >= end ? "it starts after the film ends" : "it starts after its own end"
                continue
            }
            do {
                let start = begins + heard.after
                let lane = lanes.firstIndex { $0.end <= start } ?? lanes.count
                if lane == lanes.count {
                    guard let new = whole.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw Sight.undrawn }
                    lanes.append((new, .zero))
                }
                try hear(track, heard.range, on: lanes[lane].track, at: start, level: sound.level)
                lanes[lane].end = start + heard.range.duration
                lengths[sound.id] = (heard.after + heard.range.duration).seconds
            } catch {
                notes[sound.id] = "it can\u{2019}t be read"
                unheard.append(called(sound.id, sound.words, take) + ": it can\u{2019}t be read")
            }
        }

        let mix = AVMutableAudioMix()
        mix.inputParameters = Array(levels.values)
        for track in whole.tracks where track.segments.isEmpty { whole.removeTrack(track) }
        withExtendedLifetime((media, ground)) {}
        guard let pictures = whole.copy() as? AVComposition, let mixed = mix.copy() as? AVAudioMix else { throw Sight.undrawn }
        let video = AVVideoComposition(configuration: .init(
            colorPrimaries: AVVideoColorPrimaries_ITU_R_709_2, colorTransferFunction: AVVideoTransferFunction_ITU_R_709_2,
            colorYCbCrMatrix: AVVideoYCbCrMatrix_ITU_R_709_2, customVideoCompositorClass: ReelCompositor.self,
            frameDuration: CMTime(value: 1000, timescale: CMTimeScale((rate * 1000).rounded())), instructions: instructions, renderSize: size))
        return ReelFilm(reel: reel, places: places, size: size, notes: notes, lengths: lengths, unheard: unheard, film: Built(pictures: pictures, video: video, mix: mixed))
    }

    @MainActor public func item() -> AVPlayerItem {
        let item = AVPlayerItem(asset: film.pictures)
        item.videoComposition = film.video
        item.audioMix = film.mix
        return item
    }

    @concurrent public func pictures(at moments: [Double], side: Int) async throws -> [CGImage] {
        try await decoded(moments, side: side, area: Sight.whole).map(\.image)
    }

    @concurrent func decoded(_ moments: [Double], side: Int, area: CGRect) async throws -> [(image: CGImage, at: Double)] {
        let frames = AVAssetImageGenerator(asset: film.pictures)
        frames.videoComposition = film.video
        frames.maximumSize = CGSize(width: side, height: side)
        return try await Sight.decode(frames, moments, through: seconds, area: area)
    }

    @concurrent public func write(to file: URL) async throws {
        guard unheard.isEmpty else { throw Unheard(sounds: unheard) }
        guard let leaving = AVAssetExportSession(asset: film.pictures, presetName: AVAssetExportPresetHighestQuality) else { throw Sight.undrawn }
        leaving.videoComposition = film.video
        leaving.audioMix = film.mix
        leaving.shouldOptimizeForNetworkUse = true
        try await leaving.export(to: file, as: .mp4)
    }

    private static func time(_ seconds: Double) -> CMTime {
        CMTime(value: CMTimeValue((seconds * Reel.ticks).rounded()), timescale: CMTimeScale(Reel.ticks))
    }

    private static func even(_ size: CGSize) -> CGSize {
        CGSize(width: max(2, (size.width / 2).rounded() * 2), height: max(2, (size.height / 2).rounded() * 2))
    }

    private static func reached(_ files: [URL]) async -> [URL: AVURLAsset] {
        let media = Dictionary(files.filter { !isStill($0) }.map { ($0, AVURLAsset(url: $0)) }) { first, _ in first }
        await withTaskGroup(of: Void.self) { group in
            for one in media.values { group.addTask { _ = try? await one.load(.tracks) } }
        }
        return media
    }

    private static func isStill(_ file: URL) -> Bool {
        let stills: [ThingShape.Kind] = [.picture, .document, .page, .model]
        return ThingShape.Kind(type: file.pathExtension).map(stills.contains) ?? false
    }

    private static func open(_ file: URL?, _ media: [URL: AVURLAsset]) async -> Opened {
        guard let file, FileManager.default.isReadableFile(atPath: file.path) else { return Opened(wrong: "its take is missing") }
        guard file.pathExtension.lowercased() != Reel.type else { return Opened(wrong: "a film can\u{2019}t stand inside a film; export it and use that") }
        if isStill(file) { return Opened(isStill: true) }
        do {
            guard let asset = media[file] else { return Opened(wrong: "its take can\u{2019}t be read") }
            var opened = Opened()
            if let film = try await asset.loadTracks(withMediaType: .video).first {
                let (range, size, turned, rate) = try await film.load(.timeRange, .naturalSize, .preferredTransform, .nominalFrameRate)
                opened.film = film
                (opened.filmRange, opened.turned, opened.rate) = (range, turned, rate)
                opened.size = CGRect(origin: .zero, size: size).applying(turned).size
            }
            if let sound = try await asset.loadTracks(withMediaType: .audio).first {
                (opened.sound, opened.soundRange) = (sound, try await sound.load(.timeRange))
            }
            if opened.film == nil, opened.sound == nil { opened.wrong = "its take has no picture and no sound" }
            return opened
        } catch { return Opened(wrong: "its take can\u{2019}t be read") }
    }
}

struct ReelSeen: TimedPictures {
    let film: ReelFilm
    let shape: ThingShape
    let unit = "moment"

    init(_ film: ReelFilm) throws {
        guard let shape = ThingShape(.movie, film.size, seconds: film.seconds) else { throw Sight.undrawn }
        (self.film, self.shape) = (film, shape)
    }

    var moments: [Double] {
        let places = film.places
        return places.count <= Sight.onSheet ? places.map { ($0.at + $0.end) / 2 }
            : Sight.samples(0..<film.seconds, count: Sight.onSheet)
    }
    var count: Int { film.places.count }
    var extent: String { Reel.clock(film.seconds) }
    var first: Double {
        let places = film.places
        return (places.first { $0.take != nil } ?? places.first).map { ($0.at + $0.end) / 2 } ?? 0
    }
    func holds(_ at: Double) -> Bool { at >= 0 && at <= film.seconds }
    func name(_ at: Double) -> String {
        let place = film.place(at: at), words = PartFace.oneLine(place?.words ?? "", limit: 24)
        return unsafe [String(format: "%.3fs", at), words.isEmpty ? place?.id ?? "" : words].joined(separator: " ") + (place.flatMap { film.notes[$0.id] } == nil ? "" : " (missing)")
    }

    @concurrent func frames(at moments: [Double], area: CGRect, side: Int) async throws -> [(image: CGImage, at: Double)] {
        let whole = area == Sight.whole ? side : Int(max(film.size.width, film.size.height))
        return try await film.decoded(moments, side: whole, area: area)
    }
}
#endif
