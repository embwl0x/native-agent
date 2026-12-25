import CoreFoundation
import Foundation
import ImageIO
import PersistenceCore
// Blueprint: | `CodexImageRaster.swift` | Raster validation and the measured size and format on both routes |

struct CodexImageRaster {
    var format: String
    var width: Int
    var height: Int
    var hasAlpha: Bool
    var mimeType: String { "image/\(format)" }

    func evidence(size: String?, format requested: String) -> [String: JSONValue] {
        [
            "actualFormat": .string(format), "actualWidth": .int(Int64(width)), "actualHeight": .int(Int64(height)),
            "actualHasAlpha": .bool(hasAlpha), "requestedOutputFormat": .string(requested),
            "formatFulfillment": .string(format == requested ? "fulfilled" : "not_fulfilled"),
            "sizeFulfillment": .string(sizeFulfillment(size)),
        ]
    }

    private func sizeFulfillment(_ size: String?) -> String {
        let asked = size?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        if asked.isEmpty || asked == "auto" { return "backend_selected" }
        if asked == "\(width)x\(height)" { return "fulfilled" }
        let parts = asked.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, let w = Double(parts[0]), let h = Double(parts[1]), w > 0, h > 0 else { return "not_fulfilled" }
        let wanted = w / h, got = Double(width) / Double(height)
        return wanted.isFinite && abs(wanted - got) <= 0.02 * max(wanted, got) ? "fulfilled" : "not_fulfilled"
    }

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
