import Foundation
import CoreFoundation
import CoreGraphics
import ImageIO
// Blueprint: | `TranscriptAttachmentPreview.swift` | Embedded PNG preview for a transcript attachment |

public struct TranscriptAttachmentPreview: Codable, Hashable, Sendable {
    public let png: Data?
    public init(png: Data?) { self.png = png }

    public static func thumbnail(from source: CGImageSource, index: Int = 0, maxDimension: Int, caching: Bool = true) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, index, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCache: caching,
            kCGImageSourceShouldCacheImmediately: caching,
            kCGImageSourceThumbnailMaxPixelSize: maxDimension
        ] as CFDictionary)
    }
}
