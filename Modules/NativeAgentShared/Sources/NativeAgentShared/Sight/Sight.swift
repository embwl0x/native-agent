#if os(macOS)
import AppKit
import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import ImageIO
import QuickLookThumbnailing
import SceneKit
// Blueprint: | `Sight.swift` | `Sight`: a file looked at, one way for all of them: a movie at its seconds, a film of places at each place with its words, a document at its pages, a page at its screens, a 3D model from its sides, a sound by its wave and a picture at its frames or pages; one sheet of named samples at the times actually decoded, with a moment that one by itself, and a part of either drawn from the file at its own full size; a PDF from the bytes already read too, without the pages withheld; a held area and its whole from one frame; what a file measures, and its first picture |

public struct Sight: Sendable {
    public struct Moment: Sendable, Equatable {
        public let at: Double
        public let name: String
        public var asked: Double? = nil
    }

    public static let whole = CGRect(x: 0, y: 0, width: 1, height: 1)
    public static let onSheet = 12

    static func moments(in seconds: Double) -> Int { max(1, Int(min(Double(onSheet), seconds * 4))) }

    public let image: CGImage
    public let shape: ThingShape
    public let moments: [Moment]
    public let count: Int

    public static func isSeen(type: String) -> Bool { ThingShape.Kind(type: type) != nil }

    @concurrent public static func shape(of file: URL, type: String? = nil, takes: [String: URL] = [:]) async -> ThingShape? {
        guard let kind = ThingShape.Kind(type: type ?? file.pathExtension) else { return nil }
        if kind == .sound { return try? ThingShape(.sound, SoundWave.size, seconds: SoundWave.open(file).seconds) }
        if kind == .page { return ThingShape(.page, PageSight.screen) }
        if kind == .model { return (try? SolidScene(file)) == nil ? nil : ThingShape(.model, SolidScene.size) }
        return try? await opened(file, type, kind, folder: file.deletingLastPathComponent(), takes: takes).shape
    }

    @concurrent public static func first(of file: URL, type: String? = nil, folder: URL? = nil, takes: [String: URL] = [:], side: Int) async throws -> CGImage {
        let sort = try kind(file, type), beside = folder ?? file.deletingLastPathComponent()
        return try await inTurn(sort) {
            let seen = try await opened(file, type, sort, folder: beside, takes: takes)
            return try await seen.pictures(at: [seen.first], area: whole, side: side)[0]
        }
    }

    @concurrent public static func look(_ file: URL, type: String? = nil, takes: [String: URL] = [:], at moment: Double? = nil, area: CGRect = whole,
                                        side: Int, interval: Range<Double>? = nil) async throws -> Sight {
        let sort = try kind(file, type)
        return try await inTurn(sort) {
            try await looked(try await opened(file, type, sort, folder: file.deletingLastPathComponent(), takes: takes, moment: moment), at: moment, area: area, side: side, interval: interval)
        }
    }

    @concurrent public static func look(_ file: URL, type: String, takes: [String: URL], holding spot: InHand.Spot,
                                        side: Int) async throws -> (frame: CGImage, detail: CGImage) {
        let sort = try kind(file, type)
        return try await inTurn(sort) {
            let seen = try await opened(file, type, sort, folder: file.deletingLastPathComponent(), takes: takes, moment: spot.at)
            let area = spot.area
            guard !area.isEmpty else { throw undrawn }
            if let movie = seen as? MovieSight, let at = spot.at, at > movie.pictured { throw undrawn }
            if sort == .movie || (sort == .picture && !(seen is Vector)) {
                let at = spot.at ?? (sort == .picture ? seen.first : nil)
                guard at != nil || seen.moments.count == 1 else { throw momentNeeded(seen) }
                guard let longest = Int(exactly: max(seen.shape.width, seen.shape.height).rounded(.up)) else { throw undrawn }
                let frame = try await looked(seen, at: at, area: whole, side: longest).image
                try Task.checkCancellation()
                return (frame, try part(area, of: frame))
            }
            let frame = try await looked(seen, at: spot.at, area: whole, side: min(side, 1024)).image
            return (frame, try await looked(seen, at: spot.at, area: area, side: side).image)
        }
    }

    @concurrent public static func look(pdf: Data, named name: String, at moment: Double? = nil, area: CGRect = whole, side: Int,
                                        hiding: Set<Int> = []) async throws -> Sight {
        guard let pages = try Pages(name, { CGDataProvider(data: pdf as CFData).flatMap { CGPDFDocument($0) } }) else { throw undrawn }
        return try await looked(pages, at: moment, area: area, side: side, hiding: hiding)
    }

    private static func inTurn<Seen: Sendable>(_ kind: ThingShape.Kind, _ work: @escaping @Sendable () async throws -> Seen) async throws -> Seen {
        kind == .page ? try await PageSight.alone(work) : try await work()
    }

    static func looked(_ seen: any Seeable, at moment: Double?, area: CGRect, side: Int, hiding: Set<Int> = [], interval: Range<Double>? = nil) async throws -> Sight {
        let part = area.intersection(whole)
        guard !part.isEmpty, whole.insetBy(dx: -0.001, dy: -0.001).contains(area) else {
            throw PartCallError(code: "no_such_part", message: "crop is [x, y, width, height] as parts of the whole, each from 0 to 1, and it must hold some of it.")
        }
        let requested: [Double]
        if let interval {
            guard let length = seen.shape.seconds, seen is any TimedPictures, moment == nil, part == whole,
                  interval.lowerBound >= 0, interval.upperBound <= length, !interval.isEmpty else {
                throw PartCallError(code: "bad_interval", message: "Use interval:[start,end] inside the film, without at or crop. This file has " + seen.extent + ".")
            }
            requested = samples(interval, count: onSheet)
        } else if let moment {
            guard seen.holds(moment) else { throw PartCallError(code: "no_such_moment", message: "at is outside this file: it has " + seen.extent + ".") }
            guard hiding.isEmpty || !hiding.contains(Int(moment)) else { throw withheld }
            requested = [moment]
        } else {
            requested = hiding.isEmpty ? seen.moments : seen.moments.filter { !hiding.contains(Int($0)) }
        }
        guard !requested.isEmpty else { throw withheld }
        guard requested.count == 1 || part == whole else {
            throw momentNeeded(seen)
        }
        try Task.checkCancellation()
        let layout = requested.count > 1 ? Sheet(count: requested.count, shape: seen.shape.size, side: side) : nil
        let size = layout?.cellSide ?? side
        let images: [CGImage], shown: [Moment]
        if let timed = seen as? any TimedPictures {
            let frames = try await timed.frames(at: requested, area: part, side: size)
            images = frames.map(\.image)
            shown = zip(requested, frames).map { asked, frame in
                Moment(at: frame.at, name: seen.name(frame.at), asked: asked)
            }
        } else {
            images = try await seen.pictures(at: requested, area: part, side: size)
            shown = requested.map { Moment(at: $0, name: seen.name($0)) }
        }
        guard images.count == requested.count else { throw undrawn }
        let count = seen.count
        let labels = shown.map { moment in
            if moment.asked != nil { return "sample " + moment.name }
            return count > shown.count ? "\(moment.name)/\(count)" : moment.name
        }
        let image = try layout?.draw(images, labels: labels) ?? images[0]
        return Sight(image: image, shape: seen.shape, moments: shown, count: count)
    }

    static func samples(_ interval: Range<Double>, count: Int) -> [Double] {
        let step = (interval.upperBound - interval.lowerBound) / Double(count)
        return (0..<count).map { min(interval.upperBound.nextDown, interval.lowerBound + (Double($0) + 0.5) * step) }
    }

    private static func kind(_ file: URL, _ type: String?) throws -> ThingShape.Kind {
        guard let kind = ThingShape.Kind(type: type ?? file.pathExtension) else {
            throw PartCallError(code: "nothing_to_see", message: "\(file.lastPathComponent) is not a kind of file I can look at.")
        }
        return kind
    }

    private static func opened(_ file: URL, _ type: String?, _ kind: ThingShape.Kind, folder: URL, takes: [String: URL], moment: Double? = nil) async throws -> any Seeable {
        if (type ?? file.pathExtension).lowercased() == Reel.type {
            return try ReelSeen(try await ReelFilm.made(Reel(String(contentsOf: file, encoding: .utf8)), takes: takes))
        }
        switch kind {
        case .picture:
            if let source = Raster.Original.file(file).open(), Raster.holdsPixels(source) {
                return try Raster.open(.file(file), source, at: moment)
            }
            return try Vector(file)
        case .movie:
            guard let movie = try await MovieSight(file) else {
                throw PartCallError(code: "no_picture", message: "I found no video track in \(file.lastPathComponent).")
            }
            return movie
        case .sound: return try await Heard(file)
        case .document:
            if let pages = try Pages(file.lastPathComponent, { CGPDFDocument(file as CFURL) }) { return pages }
            return try await FirstPage(file)
        case .page: return try await PageSight.open(file, folder: folder)
        case .model: return Model(file: file)
        }
    }

    private static func momentNeeded(_ seen: any Seeable) -> PartCallError {
        PartCallError(code: "moment_needed", message: "crop is a part of one \(seen.unit): pass at with it.")
    }

    public static var undrawn: PartCallError { PartCallError(code: "undrawn", message: "This file could not be drawn.") }

    public static var withheld: PartCallError {
        PartCallError(code: "page_withheld", message: "Something secret was taken out of what this page says, so its picture is not shown.")
    }

    static func canvas(_ size: CGSize, white: CGFloat) -> CGContext? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = unsafe CGContext(data: nil, width: max(1, Int(size.width.rounded())), height: max(1, Int(size.height.rounded())), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(gray: white, alpha: 1)
        context.fill(CGRect(origin: .zero, size: size))
        context.interpolationQuality = .high
        return context
    }

    static func part(_ area: CGRect, of image: CGImage) throws -> CGImage {
        guard area != whole else { return image }
        let place = CGRect(x: area.minX * CGFloat(image.width), y: area.minY * CGFloat(image.height),
                           width: area.width * CGFloat(image.width), height: area.height * CGFloat(image.height)).integral
        guard let part = image.cropping(to: place) else { throw undrawn }
        return part
    }
}

protocol Seeable: Sendable {
    var shape: ThingShape { get }
    var moments: [Double] { get }
    var count: Int { get }
    var unit: String { get }
    var extent: String { get }
    var first: Double { get }
    func name(_ at: Double) -> String
    func holds(_ at: Double) -> Bool
    @concurrent func pictures(at moments: [Double], area: CGRect, side: Int) async throws -> [CGImage]
}

protocol Paged: Seeable {}

extension Paged {
    var moments: [Double] { (1...min(count, Sight.onSheet)).map { Double($0) } }
    var extent: String { "\(count) \(unit)\(count == 1 ? "" : "s")" }
    var first: Double { 1 }
    func name(_ at: Double) -> String { "\(unit) \(Int(at))" }
    func holds(_ at: Double) -> Bool { at >= 1 && at <= Double(count) && at.rounded() == at }
}

protocol TimedPictures: Seeable {
    @concurrent func frames(at moments: [Double], area: CGRect, side: Int) async throws -> [(image: CGImage, at: Double)]
}

extension TimedPictures {
    @concurrent func pictures(at moments: [Double], area: CGRect, side: Int) async throws -> [CGImage] {
        try await frames(at: moments, area: area, side: side).map(\.image)
    }
}

private struct Vector: Paged {
    let file: URL
    let shape: ThingShape
    let count = 1
    let unit = "picture"

    init(_ file: URL) throws {
        guard let size = NSImage(contentsOf: file)?.size, let shape = ThingShape(.picture, size) else { throw Sight.undrawn }
        (self.file, self.shape) = (file, shape)
    }

    @concurrent func pictures(at moments: [Double], area: CGRect, side: Int) async throws -> [CGImage] {
        guard let image = NSImage(contentsOf: file) else { throw Sight.undrawn }
        let part = CGSize(width: area.width * image.size.width, height: area.height * image.size.height), scale = CGFloat(side) / max(part.width, part.height)
        guard let context = Sight.canvas(CGSize(width: part.width * scale, height: part.height * scale), white: 1) else { throw Sight.undrawn }
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -area.minX * image.size.width, y: -(1 - area.maxY) * image.size.height)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: CGRect(origin: .zero, size: image.size))
        NSGraphicsContext.restoreGraphicsState()
        guard let drawn = context.makeImage() else { throw Sight.undrawn }
        return moments.map { _ in drawn }
    }
}

public struct MovieSight: TimedPictures {
    let file: URL
    public let shape: ThingShape
    public let nominalFPS: Double?
    let seconds: Double
    let pictured: Double
    let unit = "moment"
    let first = 0.0

    public init?(_ file: URL) async throws {
        let asset = AVURLAsset(url: file)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { return nil }
        let length = try await asset.load(.duration)
        let (range, natural, turned, rate) = try await track.load(.timeRange, .naturalSize, .preferredTransform, .nominalFrameRate)
        nominalFPS = rate.isFinite && rate > 0 ? Double(rate) : nil
        let ending = range.end
        seconds = length.isNumeric ? max(0, length.seconds) : 0
        pictured = ending.isNumeric && ending.seconds > 0 ? min(seconds, ending.seconds) : seconds
        guard seconds > 0, let shape = ThingShape(.movie, CGRect(origin: .zero, size: natural).applying(turned).size, seconds: seconds) else { throw Sight.undrawn }
        (self.file, self.shape) = (file, shape)
    }

    public func look(at moment: Double?, area: CGRect, side: Int, interval: Range<Double>?) async throws -> Sight {
        try await Sight.looked(self, at: moment, area: area, side: side, interval: interval)
    }

    var count: Int { Sight.moments(in: seconds) }
    var moments: [Double] { Sight.samples(0..<pictured, count: count) }
    var extent: String { unsafe String(format: "%.3f seconds", seconds) }
    func holds(_ at: Double) -> Bool { at >= 0 && at <= seconds }
    func name(_ at: Double) -> String { unsafe String(format: "%.3fs", at) }

    @concurrent func frames(at moments: [Double], area: CGRect, side: Int) async throws -> [(image: CGImage, at: Double)] {
        let film = AVAssetImageGenerator(asset: AVURLAsset(url: file))
        film.appliesPreferredTrackTransform = true
        if area == Sight.whole { film.maximumSize = CGSize(width: side, height: side) }
        return try await Sight.decode(film, moments, through: pictured, area: area)
    }
}

extension Sight {
    static func decode(_ film: sending AVAssetImageGenerator, _ moments: [Double], through end: Double, area: CGRect) async throws -> [(image: CGImage, at: Double)] {
        (film.requestedTimeToleranceBefore, film.requestedTimeToleranceAfter) = (.zero, .zero)
        var pictures: [(image: CGImage, at: Double)] = []
        for at in moments {
            try Task.checkCancellation()
            let time = CMTime(seconds: min(at, max(0, end - 0.0005)), preferredTimescale: 1_000_000_000)
            let frame = try await film.image(at: time)
            guard frame.actualTime.isNumeric else { throw undrawn }
            pictures.append((try part(area, of: frame.image), frame.actualTime.seconds))
        }
        return pictures
    }
}

private struct Pages: Paged {
    let document: @Sendable () -> CGPDFDocument?
    let shape: ThingShape
    let count: Int
    let unit = "page"

    init?(_ name: String, _ source: @escaping @Sendable () -> CGPDFDocument?) throws {
        guard let document = source() else { return nil }
        guard document.isUnlocked, let first = document.page(at: 1), let shape = ThingShape(.document, Self.size(first)) else {
            throw PartCallError(code: "document_locked", message: "\(name) is locked or empty, so no page can be drawn.")
        }
        (self.document, self.shape, count) = (source, shape, document.numberOfPages)
    }

    private static func size(_ page: CGPDFPage) -> CGSize {
        let box = page.getBoxRect(.cropBox).size
        return page.rotationAngle % 180 == 0 ? box : CGSize(width: box.height, height: box.width)
    }

    @concurrent func pictures(at moments: [Double], area: CGRect, side: Int) async throws -> [CGImage] {
        guard let document = document() else { throw Sight.undrawn }
        return try moments.map { at in
            try Task.checkCancellation()
            guard let page = document.page(at: Int(at)) else { throw Sight.undrawn }
            let size = Self.size(page), part = CGSize(width: area.width * size.width, height: area.height * size.height)
            let scale = CGFloat(side) / max(part.width, part.height)
            guard let context = Sight.canvas(CGSize(width: part.width * scale, height: part.height * scale), white: 1) else { throw Sight.undrawn }
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: -area.minX * size.width, y: -(1 - area.maxY) * size.height)
            context.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size), rotate: 0, preserveAspectRatio: true))
            context.drawPDFPage(page)
            guard let image = context.makeImage() else { throw Sight.undrawn }
            return image
        }
    }
}

private struct FirstPage: Paged {
    let file: URL
    let shape: ThingShape
    let count = 1
    let unit = "first page"
    let extent = "only its first page to look at"

    init(_ file: URL) async throws {
        guard let shape = ThingShape(.document, try await Self.drawn(file, side: 1024)) else { throw Sight.undrawn }
        (self.file, self.shape) = (file, shape)
    }

    private static func drawn(_ file: URL, side: Int) async throws -> CGSize {
        let image = try await thumbnail(file, side: side)
        return CGSize(width: image.width, height: image.height)
    }

    @concurrent private static func thumbnail(_ file: URL, side: Int) async throws -> CGImage {
        let request = QLThumbnailGenerator.Request(fileAt: file, size: CGSize(width: side, height: side), scale: 1, representationTypes: .thumbnail)
        return try await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).cgImage
    }

    @concurrent func pictures(at moments: [Double], area: CGRect, side: Int) async throws -> [CGImage] {
        let whole = Int(min(4096, CGFloat(side) / max(area.width, area.height)))
        let image = try Sight.part(area, of: try await Self.thumbnail(file, side: whole))
        return moments.map { _ in image }
    }
}

private struct Model: Seeable {
    let file: URL
    let count = SolidScene.sides.count
    let unit = "side"
    let extent = "sides from 0 to 360 degrees"
    let first = 0.0
    var shape: ThingShape { ThingShape(.model, SolidScene.size)! }
    var moments: [Double] { SolidScene.sides.map(\.turned) }

    func name(_ at: Double) -> String { SolidScene.sides.first { $0.turned == at }?.name ?? "turned \(Int(at)) degrees" }
    func holds(_ at: Double) -> Bool { (0...360).contains(at) }

    @concurrent func pictures(at moments: [Double], area: CGRect, side: Int) async throws -> [CGImage] {
        let solid = try SolidScene(file), renderer = SCNRenderer(device: nil, options: nil)
        renderer.scene = solid.scene
        renderer.pointOfView = solid.camera
        renderer.autoenablesDefaultLighting = true
        let wide = min(4096, CGFloat(side) / max(area.width, area.height))
        let size = CGSize(width: wide, height: wide * SolidScene.size.height / SolidScene.size.width)
        return try moments.map { at in
            try Task.checkCancellation()
            solid.turn(to: at)
            guard let image = unsafe renderer.snapshot(atTime: 0, with: size, antialiasingMode: .multisampling4X)
                .cgImage(forProposedRect: nil, context: nil, hints: nil) else { throw Sight.undrawn }
            return try Sight.part(area, of: image)
        }
    }
}
#endif
