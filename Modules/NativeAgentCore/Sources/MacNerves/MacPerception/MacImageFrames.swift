import AppKit
import Foundation
import NativeAgentCore
import PersistenceCore
import Synchronization
// Blueprint: | `MacImageFrames.swift` | Hold image geometry by image and session identity; a batch's held images resolve first |

public enum MacImageFrames {
    private static let held = Mutex([(session: String, frame: (id: String, geometry: MacScreenViewGeometry)?)]())

    public static func markUnavailable(turn: Turn) {
        record(nil, turn: turn)
    }

    private static func record(_ frame: (id: String, geometry: MacScreenViewGeometry)?, turn: Turn) {
        let session = turn.session ?? ""
        held.withLock { held in
            held.append((session, frame))
            if held.count(where: { $0.session == session }) > 16,
               let oldest = held.firstIndex(where: { $0.session == session }) { held.remove(at: oldest) }
        }
    }

    public static func remember(_ geometry: MacScreenViewGeometry, id: String = "img-" + UUID().uuidString.prefix(8).lowercased(), turn: Turn) -> (
        fields: JSONValue,
        words: String) {
        record((id, geometry), turn: turn)
        let b = geometry.bounds, w = geometry.pixelWidth, h = geometry.pixelHeight
        func n(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%.2f", v) }
        var fields: [String: JSONValue] = [
            "id": .string(id), "width": .int(Int64(w)), "height": .int(Int64(h)),
            "screen": .object(["x": .double(b.x), "y": .double(b.y), "w": .double(b.w), "h": .double(b.h)]),
        ]
        fields["captured_at"] = geometry.capture.map { .string($0.timestamp) }
        return (.object(fields), "Image \(id) is \(w)×\(h) px covering screen points (\(n(b.x)), \(n(b.y))) \(n(b.w))×\(n(b.h)): "
            + "a point (ix, iy) in this image is screen point (\(n(b.x)) + ix*\(n(b.w))/\(w), \(n(b.y)) + iy*\(n(b.h))/\(h)); "
            + "no Retina factor to apply. act at:{x,y} takes this image's pixels as they are.")
    }
    public static func app(at place: MacImagePlace?, turn: Turn) -> String? {
        guard let place, let geometry = frame(place.image, turn: turn)?.geometry,
              let point = geometry.screenPoint(imageX: place.at.x, imageY: place.at.y),
              let pid = geometry.capture?.windows.first(where: { $0.alpha > 0.05 && $0.layer >= 0 && point.isInside($0.frame) })?.pid,
              let app = NSRunningApplication(processIdentifier: pid) else { return nil }
        return app.bundleIdentifier ?? app.localizedName
    }
    static func frame(_ id: String?, turn: Turn, context: MacOperationContext) -> (id: String, geometry: MacScreenViewGeometry)? {
        context.batchImages?[id ?? ""] ?? frame(id, turn: turn)
    }
    public static func frame(_ id: String?, turn: Turn) -> (id: String, geometry: MacScreenViewGeometry)? {
        let session = turn.session ?? ""
        return held.withLock { held in
            held.last { $0.session == session && (id == nil || $0.frame?.id == id) }?.frame
        }
    }
}
