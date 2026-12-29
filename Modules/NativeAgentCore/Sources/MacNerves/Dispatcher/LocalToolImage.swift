import NativeAgentShared
import Foundation
import Synchronization
import CoreGraphics
import NativeAgentCore
import PersistenceCore
import ImageIO
import UniformTypeIdentifiers

// Blueprint: | `LocalToolImage.swift` | `LocalToolImage`: explicitly supplied image sinks, each handing the pictures it takes to whoever keeps them, and `picture`, the one drawing of any image a model is sent (upright, PNG or JPEG, never larger than its model sees whole; a screen's or window's at least one pixel per point where that fits, sharper when small); only the model copy outlines a held area or rings a pointer, pixels never enter durable receipts |

public enum LocalToolImage {
    public static let sourceMaximumBytes = 32 * 1024 * 1024
    public static let sourceMaximumPixels = 64_000_000
    static let pictureUnchangedBytes = 512_000
    static let sharpSide = 1024.0

    public static let roundFull = "No room for another picture in this request."

    public static let pixelCapableTools: Set<String> = [
        "read_file",
        "screen",
        "app",
        "image_generate",
        "browser.screenshot",
        "browser.chrome_look",
        "browser.open_url",
    ]

    public struct ProducedImage: Sendable {
        public let shown: Bool
        public let note: String
        public let width: Int?
        public let height: Int?
    }

    public static func showProducedImage(at url: URL, name: String? = nil, carriedByReply: Bool = false, sink: Sink?) -> ProducedImage {
        func skipped(_ reason: String) -> ProducedImage {
            ProducedImage(shown: false, note: reason, width: nil, height: nil)
        }
        guard let sink else {
            return skipped("Not shown inline: this call has no model turn to display pixels in. The file is at the path above.")
        }
        let label = name ?? url.lastPathComponent
        do {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true, let size = values.fileSize, size > 0 else {
                return skipped("Not shown inline: \(label) is not a readable file.")
            }
            guard size <= sourceMaximumBytes else {
                return skipped("""
                    Not shown inline: \(label) is \(size / (1024 * 1024)) MB, over the \(sourceMaximumBytes / (1024 * 1024)) MB inline \
                    cap. Open the path above to see it.
                    """)
            }
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            guard let picture = picture(data, within: sink.limit) else {
                return skipped("Not shown inline: \(label) could not be decoded as an image.")
            }
            let id = Turn.mintID()
            guard !Task.isCancelled, sink.accept(id: id, picture: picture, name: label) else {
                return skipped("Not shown inline: \(roundFull) The file is at the path above.")
            }
            guard sink.takesImages else {
                return skipped(carriedByReply ? "The full-size image goes to the user with your reply." : "The file is at the path above.")
            }
            return ProducedImage(
                shown: true,
                note: """
                    Shown below this result at \(picture.width)x\(picture.height)\(picture.width < picture.sourceWidth
                        ? "; it is \(picture.sourceWidth)x\(picture.sourceHeight), and files.read {path, crop} shows a part of it at full size" : ""). The file is at the \
                    path above. \(carriedByReply ? "Only you see this one; the full-size image already goes to the user with your reply, so attach nothing for it." : replyHint(id))
                    """,
                width: picture.width, height: picture.height
            )
        } catch {
            return skipped("Not shown inline: \(label) could not be read (\(error.localizedDescription)).")
        }
    }

    public struct Picture: Sendable {
        public let data: Data
        public let mediaType: String
        public let width: Int, height: Int
        public let sourceWidth: Int, sourceHeight: Int

        public func block(name: String?) -> LLMContentBlock {
            .image(mediaType: mediaType, base64: data.base64EncodedString(), name: name, byteSize: data.count)
        }
    }

    public static func picture(_ data: Data, within limit: PictureLimit) -> Picture? {
        guard let drawn = thumbnail(data, within: limit) else { return nil }
        let width = drawn.pixels.width, height = drawn.pixels.height
        if !drawn.turned, data.count <= pictureUnchangedBytes, width == drawn.sourceWidth, height == drawn.sourceHeight,
           let type = drawn.type.preferredMIMEType, type == "image/png" || type == "image/jpeg" {
            return Picture(data: data, mediaType: type, width: width, height: height, sourceWidth: width, sourceHeight: height)
        }
        return jpeg(drawn.pixels, sourceWidth: drawn.sourceWidth, sourceHeight: drawn.sourceHeight)
    }

    @concurrent public static func attachment(_ data: Data, name: String?, pointer: CGPoint?, within limit: PictureLimit) async throws -> [LLMContentBlock]? {
        guard let pointer else { return try await VerifiedImageRead.attachment(data, within: limit).map { [$0.block(name: name)] } }
        guard (0..<1).contains(pointer.x), (0..<1).contains(pointer.y) else {
            return picture(data, within: limit).map { [.text("Pointer outside this capture."), $0.block(name: name)] }
        }
        guard let drawn = thumbnail(data, within: limit) else { return nil }
        let width = drawn.pixels.width, height = drawn.pixels.height
        let x = min(width - 1, Int(pointer.x * CGFloat(width))), y = min(height - 1, Int(pointer.y * CGFloat(height)))
        guard let image = render(drawn.pixels, size: (width, height), mark: .ring(x, y)) else { return nil }
        return [.text("Pointer ring at (\(x),\(y)) px from top left."), image.block(name: name)]
    }

    public static func picture(_ image: CGImage, points: Double, within limit: PictureLimit, outlining area: CGRect? = nil) -> Picture? {
        let size = limit.fitted(width: image.width, height: image.height, side: max(sharpSide, points))
        return render(image, size: size, mark: area.map(Mark.area))
    }

    private enum Mark {
        case ring(Int, Int)
        case area(CGRect)

        func draw(in context: CGContext, size: CGSize) {
            for (white, width) in [(CGFloat(0), CGFloat(4)), (1, 2)] {
                context.setStrokeColor(gray: white, alpha: 1)
                context.setLineWidth(width)
                switch self {
                case .ring(let x, let y):
                    let center = CGPoint(x: CGFloat(x) + 0.5, y: size.height - CGFloat(y) - 0.5)
                    context.strokeEllipse(in: CGRect(x: center.x - 12, y: center.y - 12, width: 24, height: 24))
                case .area(let area):
                    context.stroke(CGRect(x: area.minX * size.width, y: (1 - area.maxY) * size.height,
                                          width: area.width * size.width, height: area.height * size.height))
                }
            }
        }
    }

    private static func render(_ image: CGImage, size: (width: Int, height: Int), mark: Mark?) -> Picture? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = unsafe CGContext(data: nil, width: size.width, height: size.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        let rect = CGRect(x: 0, y: 0, width: size.width, height: size.height)
        if mark != nil {
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(rect)
        }
        context.draw(image, in: rect)
        mark?.draw(in: context, size: rect.size)
        return context.makeImage().flatMap { jpeg($0, sourceWidth: image.width, sourceHeight: image.height) }
    }

    private static func jpeg(_ pixels: CGImage, sourceWidth: Int, sourceHeight: Int) -> Picture? {
        let encoded = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(encoded, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, pixels, [
            kCGImageDestinationLossyCompressionQuality: 0.5,
            kCGImageDestinationBackgroundColor: CGColor(gray: 1, alpha: 1),
            kCGImagePropertyJFIFDictionary: [kCGImagePropertyJFIFIsProgressive: true] as CFDictionary,
        ] as CFDictionary)
        guard CGImageDestinationFinalize(destination), encoded.length > 0 else { return nil }
        return Picture(data: encoded as Data, mediaType: "image/jpeg", width: pixels.width, height: pixels.height,
                       sourceWidth: sourceWidth, sourceHeight: sourceHeight)
    }

    struct Drawn {
        let pixels: CGImage
        let type: UTType
        let sequence: (count: Int, unit: String)?
        let turned: Bool
        let sourceWidth: Int, sourceHeight: Int
    }

    static func thumbnail(_ data: Data, within limit: PictureLimit = PictureLimit(), side: Double = .infinity) -> Drawn? {
        guard let source = CGImageSourceCreateWithData(
                data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) }),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, Double(width) * Double(height) <= Double(sourceMaximumPixels) else { return nil }
        let size = limit.fitted(width: width, height: height, side: side)
        guard let pixels = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(size.width, size.height),
        ] as CFDictionary) else { return nil }
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        let sideways = orientation >= 5
        return Drawn(pixels: pixels, type: type, sequence: Sight.sequence(source), turned: orientation != 1,
                     sourceWidth: sideways ? height : width, sourceHeight: sideways ? width : height)
    }

    public static func screenshotName(of display: String, source: String, at date: Date = Date()) -> String {
        let clock = DateFormatter()
        clock.dateFormat = "HH:mm"
        let tag = StableHash.fnv1a64(source)
        return "screenshot of " + display + " at " + clock.string(from: date) + sourceMark + String(tag, radix: 16)
    }
    private static let sourceMark = " · source "

    public static func shown(_ name: String) -> String {
        name.range(of: sourceMark, options: .backwards).map { String(name[..<$0.lowerBound]) } ?? name
    }

    public static func imageNames(_ messages: [LLMMessage]) -> Set<String> {
        Set(messages.flatMap(\.content).compactMap { if case .image(_, _, let name?, _) = $0 { name } else { nil } })
    }

    public static func continuation(_ blocks: [LLMContentBlock]) -> [LLMMessage] {
        let images = blocks.filter { if case .image = $0 { return true }; return false }
        let results = blocks.filter { if case .image = $0 { return false }; return true }
        var messages: [LLMMessage] = results.isEmpty ? [] : [LLMMessage(role: .user, content: results)]
        if !images.isEmpty { messages.append(LLMMessage(role: .user, content: images)) }
        return messages
    }

    public final class Round: Sendable {
        fileprivate struct Cost: Sendable {
            var images: Int
            var tokens: Int
            var bytes: Int
            var textBytes = 0

            func fits(_ cost: Cost, density: Double) -> Bool {
                images >= cost.images && Double(tokens - cost.tokens) >= Double(textBytes) / density && bytes - cost.bytes >= textBytes
            }

            mutating func change(_ cost: Cost, by factor: Int) {
                images += factor * cost.images
                tokens += factor * cost.tokens
                bytes += factor * cost.bytes
            }
        }

        private let remaining: Mutex<Cost>
        private let maximum: Cost
        private let density: Double
        private let limit: PictureLimit
        private let imageBytes: Int

        package init(limit: PictureLimit, images: Int, tokens: Int, bytes: Int, density: Double, imageBytes: Int) {
            self.imageBytes = imageBytes
            self.limit = limit
            self.density = density
            remaining = Mutex(Cost(images: images, tokens: tokens, bytes: bytes))
            maximum = Cost(images: 1, tokens: limit.patches, bytes: min(imageBytes, limit.patches * 32 * 32 * 4))
        }

        public var hasRoom: Bool { remaining.withLock { $0.fits(maximum, density: density) } }

        package func include(_ message: LLMMessage) {
            include(textBytes: LLMMessage.inputCharacters([message], system: nil, tools: []))
        }

        package func include(textBytes: Int) {
            remaining.withLock { $0.textBytes += textBytes }
        }

        fileprivate func take(_ picture: Picture) -> Cost? {
            let cost = Cost(images: 1, tokens: limit.tokens(width: picture.width, height: picture.height),
                bytes: (picture.data.count + 2) / 3 * 4)
            return remaining.withLock {
                guard cost.bytes <= imageBytes, $0.fits(cost, density: density) else { return nil }
                $0.change(cost, by: -1)
                return cost
            }
        }

        fileprivate func giveBack(_ cost: Cost) { remaining.withLock { $0.change(cost, by: 1) } }
    }

    public final class Sink: Sendable {
        private struct State {
            var images: [(id: String, block: LLMContentBlock, cost: Round.Cost)] = []
            var closed = false
        }
        private let state = Mutex(State())
        private let keep: @Sendable (String, Picture) -> Void
        public let round: Round
        public let limit: PictureLimit
        let takesImages: Bool
        public init(round: Round, limit: PictureLimit, takesImages: Bool, keep: @escaping @Sendable (String, Picture) -> Void) {
            self.round = round
            self.limit = limit
            self.takesImages = takesImages
            self.keep = keep
        }
        fileprivate func accept(id: String, picture: Picture, name: String?) -> Bool {
            let taken = state.withLock { state in
                guard !state.closed, let cost = round.take(picture) else { return false }
                state.images.append((id, takesImages ? picture.block(name: name) : .unseenPicture(id), cost))
                return true
            }
            if taken { keep(id, picture) }
            return taken
        }
        public func finish(success: Bool) -> [LLMContentBlock] {
            state.withLock { state in
                state.closed = true
                defer { state.images = [] }
                if !success { for image in state.images { round.giveBack(image.cost) } }
                return success ? state.images.map(\.block) : []
            }
        }
        public func release(_ id: String) -> Bool {
            state.withLock { state in
                guard let index = state.images.firstIndex(where: { $0.id == id }) else { return false }
                round.giveBack(state.images.remove(at: index).cost)
                return true
            }
        }
    }

    static func failure(_ reason: String) -> JSONValue {
        .object(["ok": .bool(false), "status": .string("failed"), "error": .string(reason)])
    }

    package static func replyHint(_ id: String) -> String {
        "Only you see it. Show it to the user with reply.attach {image: \"\(id)\"}."
    }

    public static func deliver(_ data: Data, name: String, sink: Sink?) -> JSONValue {
        guard let sink else {
            return failure("Image pixels require a model turn's call; this direct text-only call cannot display an image.")
        }
        guard let picture = picture(data, within: sink.limit) else {
            return failure("Image is unreadable, unsupported, or exceeds the \(sourceMaximumPixels / 1_000_000)-megapixel limit.")
        }
        return deliver(picture, name: name, sink: sink)
    }

    public static func deliver(_ picture: Picture, name: String, id: String = Turn.mintID(), sink: Sink) -> JSONValue {
        guard !Task.isCancelled, sink.accept(id: id, picture: picture, name: name) else {
            return failure(Task.isCancelled ? "Image delivery was cancelled." : roundFull)
        }
        return .object([
            "status": .string("ok"), "image_pixels": .bool(sink.takesImages),
            "name": .string(id),
            "width": .int(Int64(picture.width)), "height": .int(Int64(picture.height)),
            "source_width": .int(Int64(picture.sourceWidth)), "source_height": .int(Int64(picture.sourceHeight)),
            "note": .string(sink.takesImages ? "Below. " + replyHint(id) : "Show it to the user with reply.attach {image: \"\(id)\"}."),
        ])
    }

}
