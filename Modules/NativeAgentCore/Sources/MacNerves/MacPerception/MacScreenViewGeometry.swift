// Blueprint: | `MacScreenViewGeometry.swift` | Translate between logical screen and captured pixel coordinates; a point beyond the image projects onto the screen for a drag's end |

public struct MacScreenViewGeometry: Sendable, Equatable {
    public let capture: MacImageCapture?
    public let bounds: MacAXFrame
    public let pixelWidth: Int
    public let pixelHeight: Int
    public init(bounds: MacAXFrame, pixelWidth: Int, pixelHeight: Int, capture: MacImageCapture? = nil) {
        self.capture = capture
        self.bounds = bounds
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }
    public init(shot: MacScreenShot) {
        self.init(bounds: shot.bounds, pixelWidth: shot.pixelWidth, pixelHeight: shot.pixelHeight, capture: shot.capture)
    }
    public var scaleX: Double {
        bounds.w > 0 ? Double(pixelWidth) / bounds.w : 0
    }
    public var scaleY: Double {
        bounds.h > 0 ? Double(pixelHeight) / bounds.h : 0
    }
    public var reportedScale: Double { min(scaleX, scaleY) }
    public func placement(mark: Int, frame: MacAXFrame) -> MacScreenMarkerPlacement? {
        guard scaleX > 0, scaleY > 0, pixelWidth > 0, pixelHeight > 0 else { return nil }
        let rect = imageRect(frame)
        let clampedX0 = max(0, min(rect.x, Double(pixelWidth)))
        let clampedY0 = max(0, min(rect.y, Double(pixelHeight)))
        let clampedX1 = max(0, min(rect.x + rect.w, Double(pixelWidth)))
        let clampedY1 = max(0, min(rect.y + rect.h, Double(pixelHeight)))
        let w = clampedX1 - clampedX0
        let h = clampedY1 - clampedY0
        guard w > 0, h > 0 else { return nil }
        return MacScreenMarkerPlacement(mark: mark, x: clampedX0, y: clampedY0, w: w, h: h)
    }
    public func intersects(_ frame: MacAXFrame) -> Bool {
        guard frame.w > 0, frame.h > 0, bounds.w > 0, bounds.h > 0 else { return false }
        let noOverlap = frame.x >= bounds.x + bounds.w
            || frame.y >= bounds.y + bounds.h
            || frame.x + frame.w <= bounds.x
            || frame.y + frame.h <= bounds.y
        return !noOverlap
    }
    public func screenPoint(imageX x: Double, imageY y: Double) -> MacPointerPosition? {
        guard scaleX > 0, scaleY > 0,
              x >= 0, x < Double(pixelWidth), y >= 0, y < Double(pixelHeight) else { return nil }
        return MacPointerPosition(x: bounds.x + x / scaleX, y: bounds.y + y / scaleY)
    }
    public func projectedPoint(imageX x: Double, imageY y: Double) -> MacPointerPosition? {
        guard scaleX > 0, scaleY > 0 else { return nil }
        return MacPointerPosition(x: bounds.x + x / scaleX, y: bounds.y + y / scaleY)
    }
    public func imageRect(_ frame: MacAXFrame) -> VisionRect {
        VisionRect(x: (frame.x - bounds.x) * scaleX, y: (frame.y - bounds.y) * scaleY,
            w: frame.w * scaleX, h: frame.h * scaleY)
    }
    public func screenRect(_ rect: VisionRect) -> MacAXFrame {
        MacAXFrame(x: bounds.x + rect.x / scaleX, y: bounds.y + rect.y / scaleY,
            w: rect.w / scaleX, h: rect.h / scaleY)
    }
}
