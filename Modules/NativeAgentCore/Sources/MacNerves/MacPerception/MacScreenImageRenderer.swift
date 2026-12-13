import CoreGraphics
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
    func renderPNG(
        shot: MacScreenShot,
        placements: [MacScreenMarkerPlacement],
        secretFrames: [MacAXFrame],
        downscale: Double
    ) -> Data?
}
