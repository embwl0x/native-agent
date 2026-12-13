import Foundation
import NativeAgentShared
// Blueprint: | `CodexImageReference.swift` | Validated image reference for a Codex request |

struct CodexImageReference: Sendable, Equatable {
    var data: Data
    var mimeType: String
    var sha256: String { SHA256Hex.of(data) }

    static let maximumBytes = 8 * 1024 * 1024
    static let maximumTotalBytes = 20 * 1024 * 1024

    static func readAuthorized(_ url: URL) throws -> Self {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize,
              size > 0, size <= maximumBytes else {
            throw ImageGenerationToolError.unsupportedControl("Each reference must be a nonempty regular PNG, JPEG or WebP file of at most 8 MiB.")
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maximumBytes + 1) ?? Data()
        guard data.count <= maximumBytes, let raster = CodexImageRaster.inspect(data) else {
            throw ImageGenerationToolError.invalidImageData
        }
        return Self(data: data, mimeType: raster.mimeType)
    }
}
