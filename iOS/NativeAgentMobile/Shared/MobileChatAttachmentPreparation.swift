import CoreFoundation
import Foundation
import UIKit
import ImageIO
import NativeAgentShared
import UniformTypeIdentifiers
// Blueprint: | `MobileChatAttachmentPreparation.swift` | Phone files and photos for Chat, Share and requests. Chosen pictures keep capture time and, while Location is on, place. Files retain their size. |

enum MobileChatAttachmentPreparation {
    static func fileAttachment(from url: URL) throws -> MultimodalAttachment {
        let shape = ChatAttachmentTypeResolver.anyTypeAndMime(forExtension: url.pathExtension)
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?
        var result: Result<Data, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { readable in
            result = Result {
                let size = try readable.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                try checkSize(size)
                let bytes = try Data(contentsOf: readable)
                try checkSize(bytes.count)
                return bytes
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw CocoaError(.fileReadUnknown) }
        let bytes = try picture(result.get(), whole: true)
        return MultimodalAttachment(id: UUID().uuidString, type: shape.type,
            base64: bytes.base64EncodedString(), mime: shape.mime, name: url.lastPathComponent, byteSize: bytes.count)
    }

    private static func checkSize(_ size: Int) throws {
        guard size > 0 else { throw failure("The file is empty.") }
        guard size <= ChatAttachmentTypeResolver.fileByteLimit else { throw failure("Choose a file up to 10 MB or attach it on your Mac.") }
    }

    static func thumbnail(from data: Data, maxDimension: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = TranscriptAttachmentPreview.thumbnail(from: source, maxDimension: maxDimension) else { return nil }
        return UIImage(cgImage: image)
    }

    static func picture(_ data: Data, takenAt moment: Date? = nil, whole: Bool = false, forRequest: Bool = false) throws -> Data {
        let sharesPlace = SharedChatInbox.sharesPicturePlace
        if whole { return sharesPlace ? data : try placeless(data) }
        var taken = moment.map { PictureTaken(at: $0) } ?? PictureTaken(data)
        if !sharesPlace { taken?.place = nil }
        guard let picture = drawn(data, taken: taken, forRequest: forRequest) else { throw failure("This picture could not be prepared for chat.") }
        return picture
    }

    private static func placeless(_ data: Data) throws -> Data {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), saysPlace(source) else { return data }
        let bytes = NSMutableData()
        guard let type = CGImageSourceGetType(source),
              let copy = CGImageDestinationCreateWithData(bytes, type, CGImageSourceGetCount(source), nil) else { throw placeStays }
        let isWritten: Bool
        if type as String == UTType.png.identifier {
            CGImageDestinationAddImageFromSource(copy, source, 0, [kCGImagePropertyGPSDictionary: kCFNull as Any,
                                                                  kCGImageMetadataShouldExcludeGPS: true] as CFDictionary)
            isWritten = CGImageDestinationFinalize(copy)
        } else {
            guard let said = CGImageSourceCopyMetadataAtIndex(source, 0, nil), let kept = CGImageMetadataCreateMutableCopy(said) else { throw placeStays }
            for path in placePaths(said) { CGImageMetadataRemoveTagWithPath(kept, nil, path as CFString) }
            isWritten = CGImageDestinationCopyImageSource(copy, source, [kCGImageDestinationMetadata: kept,
                                                                        kCGImageDestinationMergeMetadata: false] as CFDictionary, nil)
        }
        guard isWritten, let written = CGImageSourceCreateWithData(bytes as CFData, nil), !saysPlace(written) else { throw placeStays }
        return bytes as Data
    }

    private static func saysPlace(_ source: CGImageSource) -> Bool {
        (0..<CGImageSourceGetCount(source)).contains { index in
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
            return properties?[kCGImagePropertyGPSDictionary] != nil
                || CGImageSourceCopyMetadataAtIndex(source, index, nil).map { !placePaths($0).isEmpty } == true
        }
    }

    private static func placePaths(_ metadata: CGImageMetadata) -> [String] {
        var paths: [String] = []
        CGImageMetadataEnumerateTagsUsingBlock(metadata, nil, nil) { path, _ in
            if (path as String).contains("GPS") { paths.append(path as String) }
            return true
        }
        return paths
    }

    private static var placeStays: NSError {
        failure("I can't take out of this picture where it was taken. Choose it from Photos instead, or turn on Location in Phone senses.")
    }

    private static func failure(_ words: String) -> NSError {
        NSError(domain: "ChatAttachment", code: 2, userInfo: [NSLocalizedDescriptionKey: words])
    }

    static func pendingPhoto(_ jpeg: Data, name: String) -> (MultimodalAttachment, UIImage)? {
        guard let thumbnail = Self.thumbnail(from: jpeg, maxDimension: 240) else { return nil }
        return (MultimodalAttachment(id: UUID().uuidString, type: "image", base64: jpeg.base64EncodedString(), mime: "image/jpeg",
                                     name: name, byteSize: jpeg.count), thumbnail)
    }

    private static func drawn(_ data: Data, taken: PictureTaken?, forRequest: Bool) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let size = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = size[kCGImagePropertyPixelWidth] as? Int, let height = size[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let fitted = PictureLimit().fitted(width: width, height: height, side: forRequest ? 1280 : .infinity)
        let bytes = NSMutableData()
        guard let image = TranscriptAttachmentPreview.thumbnail(from: source, maxDimension: max(fitted.width, fitted.height)),
              let jpeg = CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        var properties = taken?.properties ?? [:]
        properties[kCGImageDestinationLossyCompressionQuality] = forRequest ? 0.7 : 0.78
        properties[kCGImageDestinationBackgroundColor] = CGColor(red: 1, green: 1, blue: 1, alpha: 1)
        CGImageDestinationAddImage(jpeg, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(jpeg), bytes.count <= ChatAttachmentTypeResolver.fileByteLimit else { return nil }
        return bytes as Data
    }
}
