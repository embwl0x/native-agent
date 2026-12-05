import Foundation
import PersistenceCore
// Blueprint: | `MacImageCapture.swift` | Immutable captured image provenance and point targets |

public struct MacImageCapture: Sendable, Equatable, Codable {
    struct Window: Sendable, Equatable, Codable {
        let number: Int
        let pid: Int32
        let layer: Int
        let alpha: Double
        let x: Double, y: Double, w: Double, h: Double
        var frame: MacAXFrame { MacAXFrame(x: x, y: y, w: w, h: h) }
    }
    /// Unavailable inner AX regions cannot inherit an outer control’s identity.
    public struct PointTarget: Sendable, Equatable, Codable {
        let pid: Int32
        let role: String?
        let labelDigest: String?
        let x: Double, y: Double, w: Double, h: Double
        let path: [Int]
        var windowNumber: Int? = nil
        var frame: MacAXFrame { MacAXFrame(x: x, y: y, w: w, h: h) }
    }
    let capturedAt: Date
    let windows: [Window]
    let targets: [PointTarget]?

    public func recordingTargets(_ targets: [PointTarget]) -> Self {
        // Check other input owners live; an unrelated input-transparent backing must not replace the captured AX window.
        let owners = Set(targets.map(\.pid))
        let recorded = targets.map { target in
            var target = target
            target.windowNumber = windows.first { window in
                window.pid == target.pid && MacPointerPosition(x: target.x + target.w / 2, y: target.y + target.h / 2)
                    .map { $0.isInside(window.frame) } == true
            }?.number
            return target
        }
        return Self(capturedAt: capturedAt, windows: windows.filter { owners.contains($0.pid) }, targets: recorded)
    }

    public func composing(_ layers: [(number: Int, capture: MacImageCapture?)]) -> Self {
        Self(capturedAt: layers.compactMap { $0.capture?.capturedAt }.min() ?? capturedAt,
             windows: layers.compactMap { layer in windows.first { $0.number == layer.number } },
             targets: layers.flatMap { $0.capture?.targets ?? [] })
    }

    public var json: JSONValue? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        return try? JSONValue.parse(data)
    }
    public static func from(_ json: JSONValue?) -> Self? {
        guard let json, let data = try? json.serializedData(pretty: false) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }
}
