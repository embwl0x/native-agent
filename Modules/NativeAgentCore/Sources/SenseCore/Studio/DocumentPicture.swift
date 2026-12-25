import CoreGraphics
import Foundation
import ImageIO
import NativeAgentShared
import UniformTypeIdentifiers
// Blueprint: | `DocumentPicture.swift` | A picture a document names, read once for the file it leaves as: whatever can be looked at drawn as its first picture, a picture written in the words themselves too, kept as PNG or, once that is heavy, as JPEG; and which pictures a document names |

struct DocumentPicture: Sendable {
    struct Placed: Sendable {
        let picture: DocumentPicture
        let size: CGSize
        let said: String
    }

    private static let longest = 2_400
    private static let heavy = 2_000_000

    let image: CGImage
    let data: Data
    let type: String

    static func address(_ url: URL) -> String { url.relativeString.removingPercentEncoding ?? url.relativeString }

    static func addresses(_ text: String) -> [String] {
        guard text.contains("![") else { return [] }
        var seen: Set<String> = []
        return PieceWords(text).parts.filter { !DocumentWords.isFenced($0.text) && $0.text.contains("![") }
            .flatMap { DocumentWords.read($0.text).runs.compactMap { $0.imageURL.map(address) } }.filter { seen.insert($0).inserted }
    }

    static func omission(_ address: String, index: Int, unbound: Bool) -> String {
        if address.hasPrefix("data:") { return "embedded picture \(index + 1)" }
        return unbound && address.hasPrefix("piece:") && !address.contains("@") ? "\(address) (original drawing unknown)" : address
    }

    @concurrent static func read(_ address: String, find: @Sendable (String) -> URL?) async throws -> DocumentPicture? {
        if address.hasPrefix("data:") { return try await written(address) }
        guard let file = find(address) else { return nil }
        return try await read(file)
    }

    private static func written(_ address: String) async throws -> DocumentPicture? {
        guard let comma = address.firstIndex(of: ","), address[..<comma].hasSuffix(";base64"),
              let bytes = Data(base64Encoded: String(address[address.index(after: comma)...]), options: .ignoreUnknownCharacters),
              let mime = address[..<comma].dropFirst(5).split(separator: ";").first,
              let ending = UTType(mimeType: String(mime))?.preferredFilenameExtension else { return nil }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("picture-" + UUID().uuidString + "." + ending)
        defer { try? FileManager.default.removeItem(at: file) }
        try bytes.write(to: file)
        return try await read(file)
    }

    private static func read(_ file: URL) async throws -> DocumentPicture? {
        let image: CGImage
        do { image = try await Sight.first(of: file, takes: MakeStudio.takes(of: file), side: longest) }
        catch let stopped as CancellationError { throw stopped }
        catch { return nil }
        guard let plain = encoded(image, as: .png) else { return nil }
        let opaque = [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        guard opaque, plain.count > heavy, let light = encoded(image, as: .jpeg), let source = CGDataProvider(data: light as CFData),
              let same = unsafe CGImage(jpegDataProviderSource: source, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else {
            return DocumentPicture(image: image, data: plain, type: "png")
        }
        return DocumentPicture(image: same, data: light, type: "jpeg")
    }

    private static func encoded(_ image: CGImage, as type: UTType) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data as CFMutableData, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    func fitted(in room: CGSize) -> CGSize {
        let size = CGSize(width: image.width, height: image.height)
        let scale = min(1, room.width / size.width, room.height / size.height)
        return CGSize(width: size.width * scale, height: size.height * scale)
    }
}
