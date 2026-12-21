import CoreFoundation
import CoreGraphics
import ImageIO
import Foundation
// Blueprint: | `MacScreenImageRenderer.swift` | Screen image renderer port and image-pixel marker placement |

public struct MacScreenMarkerPlacement: Sendable, Equatable {
    public let mark: Int
    public let x: Double
    public let y: Double
    public let w: Double
    public let h: Double
    public init(mark: Int, x: Double, y: Double, w: Double, h: Double) {
        self.mark = mark
        self.x = x
        self.y = y
        self.w = w
        self.h = h
    }
}
public protocol MacScreenImageRenderer: Sendable {
    func renderPNG(shot: MacScreenShot, placements: [MacScreenMarkerPlacement],
                   secretFrames: [MacAXFrame], downscale: Double) -> Data?
    func renderImage(
        shot: MacScreenShot,
        placements: [MacScreenMarkerPlacement],
        secretFrames: [MacAXFrame],
        downscale: Double
    ) -> CGImage?
}

extension MacScreenImageRenderer {
    public func renderImage(shot: MacScreenShot, placements: [MacScreenMarkerPlacement],
                            secretFrames: [MacAXFrame], downscale: Double) -> CGImage? {
        guard let data = renderPNG(shot: shot, placements: placements, secretFrames: secretFrames, downscale: downscale),
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
}

extension CoreGraphicsMacScreenImageRenderer {
    public func renderPNG(shot: MacScreenShot, placements: [MacScreenMarkerPlacement],
                          secretFrames: [MacAXFrame], downscale: Double) -> Data? {
        renderImage(shot: shot, placements: placements, secretFrames: secretFrames, downscale: downscale)
            .flatMap(CoreGraphicsMacScreenImageRenderer.encodePNG)
    }
}
