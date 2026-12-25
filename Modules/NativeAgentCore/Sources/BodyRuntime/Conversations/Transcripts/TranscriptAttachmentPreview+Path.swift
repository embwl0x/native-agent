import CoreFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import NativeAgentShared
// Blueprint: | `TranscriptAttachmentPreview+Path.swift` | The small picture a thing sent to the phone carries, drawn from its saved file as `Sight` first sees it |

extension TranscriptAttachmentPreview {
    init(of file: URL) async {
        let bytes = NSMutableData(), type = file.pathExtension
        guard let image = try? await Sight.first(of: file, type: Sight.isSeen(type: type) ? type : "png", side: 720),
              let destination = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil) else {
            self.init(png: nil)
            return
        }
        CGImageDestinationAddImage(destination, image, nil)
        self.init(png: CGImageDestinationFinalize(destination) ? bytes as Data : nil)
    }
}
