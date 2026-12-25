import CoreGraphics
import Foundation
import PersistenceCore
// Blueprint: | `MacVisionTextGeometry.swift` | `VisionRect`, `VisionSize`, `VisionTextBox`; shared image-pixel OCR geometry |

public struct VisionRect: Sendable, Equatable, Hashable {
    public let x: Double
    public let y: Double
    public let w: Double
    public let h: Double

    public init(x: Double, y: Double, w: Double, h: Double) {
        self.x = x
        self.y = y
        self.w = w
        self.h = h
    }

    init(visionBounds: CGRect, imageSize: CGSize) {
        self.init(x: visionBounds.minX * imageSize.width, y: (1 - visionBounds.maxY) * imageSize.height,
                  w: visionBounds.width * imageSize.width, h: visionBounds.height * imageSize.height)
    }

    public var maxX: Double { x + w }
    public var maxY: Double { y + h }
    public var area: Double { max(0, w) * max(0, h) }
    public var centerX: Double { x + w / 2 }
    public var centerY: Double { y + h / 2 }

    public func uncovered(by covers: [VisionRect]) -> [VisionRect] {
        covers.reduce([self]) { rest, cover in
            rest.flatMap { piece -> [VisionRect] in
                let cut = piece.intersection(cover)
                guard cut.area > 0 else { return [piece] }
                return [VisionRect(x: piece.x, y: piece.y, w: cut.x - piece.x, h: piece.h),
                        VisionRect(x: cut.maxX, y: piece.y, w: piece.maxX - cut.maxX, h: piece.h),
                        VisionRect(x: cut.x, y: piece.y, w: cut.w, h: cut.y - piece.y),
                        VisionRect(x: cut.x, y: cut.maxY, w: cut.w, h: piece.maxY - cut.maxY)].filter { $0.w > 0 && $0.h > 0 }
            }
        }
    }

    public func leavesRoomForWords(under covers: [VisionRect]) -> Bool {
        uncovered(by: covers).contains { min($0.w, $0.h) >= VisionTextLayer.smallestLinePixels }
    }

    public func intersection(_ other: VisionRect) -> VisionRect {
        let left = max(x, other.x)
        let top = max(y, other.y)
        let right = min(maxX, other.maxX)
        let bottom = min(maxY, other.maxY)
        guard right > left, bottom > top else { return VisionRect(x: 0, y: 0, w: 0, h: 0) }
        return VisionRect(x: left, y: top, w: right - left, h: bottom - top)
    }

    public func iou(_ other: VisionRect) -> Double {
        let inter = intersection(other).area
        guard inter > 0 else { return 0 }
        let union = area + other.area - inter
        guard union > 0 else { return 0 }
        return inter / union
    }

    public func coverage(by other: VisionRect) -> Double {
        guard area > 0 else { return 0 }
        return intersection(other).area / area
    }

    public func union(_ other: VisionRect) -> VisionRect {
        let left = min(x, other.x)
        let top = min(y, other.y)
        let right = max(maxX, other.maxX)
        let bottom = max(maxY, other.maxY)
        return VisionRect(x: left, y: top, w: right - left, h: bottom - top)
    }

    func geometryPrecedes(_ other: VisionRect) -> Bool {
        if y != other.y { return y < other.y }
        if x != other.x { return x < other.x }
        if w != other.w { return w < other.w }
        return h < other.h
    }

    static func readingOrder<Value>(
        _ values: [Value], rect: KeyPath<Value, VisionRect>, tolerance: Double,
        geometryPrecedes: (Value, Value) -> Bool, finalPrecedes: (Value, Value) -> Bool
    ) -> [Value] {
        func groups(_ values: [Value], coordinate: (Value) -> Double) -> [[Value]] {
            var groups: [[Value]] = []
            for value in values {
                if let anchor = groups.last?.first, coordinate(value) - coordinate(anchor) <= tolerance {
                    groups[groups.count - 1].append(value)
                } else { groups.append([value]) }
            }
            return groups
        }
        return groups(values.sorted(by: geometryPrecedes), coordinate: { $0[keyPath: rect].y }).flatMap { row in
            let byX = row.sorted {
                let x = $0[keyPath: rect].x, otherX = $1[keyPath: rect].x
                return x == otherX ? geometryPrecedes($0, $1) : x < otherX
            }
            return groups(byX, coordinate: { $0[keyPath: rect].x }).flatMap { $0.sorted(by: finalPrecedes) }
        }
    }

    public func toJSON() -> JSONValue {
        .object([
            "x": .double(x.rounded()),
            "y": .double(y.rounded()),
            "w": .double(w.rounded()),
            "h": .double(h.rounded()),
        ])
    }
}
public struct VisionSize: Sendable, Equatable {
    public let width: Double
    public let height: Double
    public init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }
}


public struct VisionTextBox: Sendable, Equatable {
    public let text: String
    public let rect: VisionRect
    public let confidence: Double
    public let source: String

    public init(text: String, rect: VisionRect, confidence: Double, source: String = "whole_frame") {
        self.text = text
        self.rect = rect
        self.confidence = confidence
        self.source = source
    }
}
