import CoreFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers
import NativeAgentShared
// Blueprint: | `TranscriptAttachmentPreview+Path.swift` | Read preview metadata from saved attachment paths |

extension TranscriptAttachmentPreview {
    init(path: String?) {
        // Keep the measured 720px decode: a 360pt transcript bubble at 2×.
        let bytes = NSMutableData()
        if let path, let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
           let image = Self.thumbnail(from: source, maxDimension: 720),
           let destination = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil) {
            CGImageDestinationAddImage(destination, image, nil)
            self.init(png: CGImageDestinationFinalize(destination) ? bytes as Data : nil)
        } else {
            self.init(png: nil)
        }
    }
}
