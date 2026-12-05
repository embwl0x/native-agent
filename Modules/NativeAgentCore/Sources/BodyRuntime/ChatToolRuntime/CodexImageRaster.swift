import CoreFoundation
import Foundation
import ImageIO
// Blueprint: | `CodexImageRaster.swift` | Raster validation and type detection |

struct CodexImageRaster {
    var format: String
    var width: Int
    var height: Int
    var hasAlpha: Bool
    var mimeType: String { "image/\(format)" }

    static func inspect(_ data: Data) -> Self? {
        guard !data.isEmpty, data.count <= 40 * 1024 * 1024,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetStatus(source) == .statusComplete,
              let type = CGImageSourceGetType(source) as String?,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, Double(width) * Double(height) <= 40_000_000 else { return nil }
        let format: String
        switch type {
        case "public.png": format = "png"
        case "public.jpeg": format = "jpeg"
        case "org.webmproject.webp": format = "webp"
        default: return nil
        }
        guard CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary) != nil else { return nil }
        return Self(format: format, width: width, height: height,
            hasAlpha: properties[kCGImagePropertyHasAlpha] as? Bool ?? false)
    }
}
