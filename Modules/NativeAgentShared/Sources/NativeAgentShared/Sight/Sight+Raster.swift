#if os(macOS)
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
// Blueprint: | `Sight+Raster.swift` | Verified picture bytes or a file, upright at the selected page or the GIF frame visible at the requested second |

extension Sight {
    public static func sequence(_ source: CGImageSource) -> (count: Int, unit: String)? {
        let count = CGImageSourceGetCount(source)
        guard count > 1, let type = CGImageSourceGetType(source) else { return nil }
        switch type as String {
        case UTType.gif.identifier: return (count, "frame")
        case UTType.tiff.identifier: return (count, "page")
        default: return nil
        }
    }

    @concurrent public static func look(image: Data, holding area: CGRect, maximumPixels: Int) async throws -> (frame: CGImage, detail: CGImage) {
        guard let source = Raster.Original.bytes(image).open() else { throw undrawn }
        let seen = try Raster.open(.bytes(image), source, maximumPixels: maximumPixels, at: nil)
        let side = Int(max(seen.shape.width, seen.shape.height))
        let frame = try await looked(seen, at: seen.first, area: whole, side: side).image
        try Task.checkCancellation()
        return (frame, try part(area, of: frame))
    }

    @concurrent public static func look(image: Data, at moment: Double?, area: CGRect, side: Int, interval: Range<Double>?,
                                        maximumPixels: Int, firstIfCropped: Bool = false) async throws -> Sight {
        guard let source = Raster.Original.bytes(image).open() else { throw undrawn }
        let seen = try Raster.open(.bytes(image), source, maximumPixels: maximumPixels, at: moment)
        let at = firstIfCropped && area != whole && moment == nil ? seen.first : moment
        return try await looked(seen, at: at, area: area, side: side, interval: interval)
    }
}

struct Raster: Paged {
    enum Original: Sendable {
        case file(URL)
        case bytes(Data)

        func open() -> CGImageSource? {
            switch self {
            case .file(let url): CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
            case .bytes(let data): CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
            }
        }
    }

    let original: Original
    let shape: ThingShape
    let count: Int
    let unit: String
    let maximumPixels: Int

    static func open(_ original: Original, _ source: CGImageSource, maximumPixels: Int = .max, at moment: Double? = nil) throws -> any Seeable {
        let sequence = Sight.sequence(source), count = sequence?.count ?? 1, unit = sequence?.unit ?? "picture"
        let page = unit == "page" ? moment.flatMap { Int(exactly: $0) } : nil
        let index = page.flatMap { (1...count).contains($0) ? $0 - 1 : nil } ?? 0
        let size = try dimensions(source, index, maximumPixels)
        guard let shape = ThingShape(.picture, size) else { throw Sight.undrawn }
        let raster = Raster(original: original, shape: shape, count: count, unit: unit, maximumPixels: maximumPixels)
        guard unit == "frame" else { return raster }
        var starts: [Double] = [], seconds = 0.0
        for index in 0..<count {
            try Task.checkCancellation()
            guard let facts = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
                  let gif = facts[kCGImagePropertyGIFDictionary] as? [CFString: Any],
                  let delay = gif[kCGImagePropertyGIFUnclampedDelayTime] as? Double, delay.isFinite, delay > 0 else { return raster }
            starts.append(seconds)
            seconds = ((seconds + delay) * 100).rounded() / 100
        }
        guard let timed = ThingShape(.picture, size, seconds: seconds) else { throw Sight.undrawn }
        return GIFAnimation(raster: raster, shape: timed, starts: starts, seconds: seconds)
    }

    static func holdsPixels(_ source: CGImageSource) -> Bool {
        (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])?[kCGImagePropertyPixelWidth] != nil
    }

    private static func dimensions(_ source: CGImageSource, _ index: Int, _ maximum: Int) throws -> CGSize {
        guard let facts = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let width = facts[kCGImagePropertyPixelWidth] as? Int, let height = facts[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= maximum / height else { throw Sight.undrawn }
        return (facts[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
            ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }

    @concurrent func pictures(at moments: [Double], area: CGRect, side: Int) async throws -> [CGImage] {
        guard let source = original.open() else { throw Sight.undrawn }
        return try moments.map { at in
            try Task.checkCancellation()
            guard holds(at) else { throw Sight.undrawn }
            let index = Int(at) - 1
            let size = try Self.dimensions(source, index, maximumPixels)
            let longest = Int(max(size.width, size.height))
            let limit = area == Sight.whole ? min(side, longest) : longest
            guard let image = TranscriptAttachmentPreview.thumbnail(from: source, index: index, maxDimension: limit, caching: false) else { throw Sight.undrawn }
            return try Sight.part(area, of: image)
        }
    }
}

private struct GIFAnimation: TimedPictures {
    let raster: Raster
    let shape: ThingShape
    let starts: [Double]
    let seconds: Double
    let first = 0.0
    let unit = "frame"
    var count: Int { starts.count }
    var extent: String { unsafe String(format: "%.2f seconds", seconds) }
    func holds(_ at: Double) -> Bool { at >= 0 && at <= seconds }
    func name(_ at: Double) -> String { unsafe String(format: "%.2fs", at) }
    var moments: [Double] { count <= Sight.onSheet ? starts : Sight.samples(0..<seconds, count: Sight.onSheet) }

    @concurrent func frames(at moments: [Double], area: CGRect, side: Int) async throws -> [(image: CGImage, at: Double)] {
        let indices = try moments.map { at in
            guard holds(at), let index = starts.lastIndex(where: { $0 <= at }) else { throw Sight.undrawn }
            return index
        }
        let images = try await raster.pictures(at: indices.map { Double($0 + 1) }, area: area, side: side)
        return zip(images, indices).map { ($0, starts[$1]) }
    }
}
#endif
