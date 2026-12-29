import Foundation
import CoreGraphics
import ImageIO
import NativeAgentShared
import PersistenceCore
import UniformTypeIdentifiers
import NativeAgentCore
// Blueprint: | `VerifiedImageRead.swift` | `VerifiedImageRead`: verified file/Chrome bytes and the same locally recognized words for files and chat without vision |


public enum VerifiedImageRead {

    package static func imageMIME(forExtension ext: String) -> String? {
        let kind = ChatAttachmentTypeResolver.anyTypeAndMime(forExtension: ext)
        return kind.type == "image" ? kind.mime : nil
    }

    package static func isImagePath(_ url: URL) -> Bool {
        imageMIME(forExtension: url.pathExtension) != nil
    }

    private static func sequence(_ data: Data) -> (count: Int, unit: String)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return Sight.sequence(source)
    }

    package static func attachment(_ data: Data, within limit: PictureLimit) async throws -> LocalToolImage.Picture? {
        guard sequence(data) != nil else { return LocalToolImage.picture(data, within: limit) }
        let sight = try await Sight.look(image: data, at: nil, area: Sight.whole, side: limit.side, interval: nil,
                                         maximumPixels: LocalToolImage.sourceMaximumPixels)
        return LocalToolImage.picture(sight.image, points: .infinity, within: limit)
    }

    static func recognized(_ image: CGImage) async throws -> (text: String, redacted: Bool, truncated: Bool, status: String) {
        let lines = try await MacAppWindowText.recognize(image: image)
        let text = lines.map { $0.text.display ?? "[redacted]" }.joined(separator: "\n")
        return (String(text.prefix(connectorResultMaxChars)), lines.contains { $0.text.secret }, text.count > connectorResultMaxChars,
                lines.isEmpty ? "no recognized text" : "recognized text")
    }

    package static func attachmentWords(_ data: Data) async throws -> String? {
        guard let drawn = LocalToolImage.thumbnail(data) else { return nil }
        let read = try await recognized(drawn.pixels)
        let scope = drawn.sequence.map { ", \($0.unit) 1 of \($0.count) only" } ?? ""
        let heading = "Picture unseen, \(read.status)\(scope)" + (read.truncated ? ", excerpt" : "")
        return read.text.isEmpty ? heading : EvidenceFrame.framed(heading + " (data)", read.text)
    }

    public static func deliver(data: Data, name: String, sink: LocalToolImage.Sink?,
                               sequence: (() -> JSONValue)? = nil, readText: ((CGImage, [String: JSONValue]) -> JSONValue)?) -> JSONValue {
        guard !data.isEmpty, data.count <= LocalToolImage.sourceMaximumBytes else {
            return LocalToolImage.failure("Image must be a nonempty regular file of at most \(LocalToolImage.sourceMaximumBytes / (1024 * 1024)) MiB.")
        }
        if let sink {
            if Self.sequence(data) != nil {
                return sequence?() ?? LocalToolImage.failure("This sequence needs a files.read turn to show its frames or pages.")
            }
            return LocalToolImage.deliver(data, name: name, sink: sink)
        }
        guard let drawn = LocalToolImage.thumbnail(data) else {
            return LocalToolImage.failure(
                "Image is unreadable, unsupported, or exceeds the \(LocalToolImage.sourceMaximumPixels / 1_000_000)-megapixel limit.")
        }
        var metadata: [String: JSONValue] = [
            "status": .string("ok"), "image_pixels": .bool(false), "read_only": .bool(true),
            "name": .string(name), "bytes": .int(Int64(data.count)),
            "type": .string(drawn.type.identifier),
            "source_width": .int(Int64(drawn.sourceWidth)),
            "source_height": .int(Int64(drawn.sourceHeight)),
        ]
        if let sequence = drawn.sequence {
            metadata["shows"] = .string("Only \(sequence.unit) 1 of \(sequence.count) \(sequence.unit)s is available for OCR.")
        }
        if let readText { return readText(drawn.pixels, metadata) }
        metadata["note"] = .string("Verified image metadata only; this call has no image slot. To see the pixels, use files.read on this file from a turn.")
        return .object(metadata)
    }
}
