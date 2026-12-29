import AppKit
import Foundation
import NativeAgentCore
import PersistenceCore
import Synchronization
// Blueprint: | `MacImageFrames.swift` | Hold image geometry by image and session identity; a batch's held images resolve first; a point belongs to the app whose window the picture drew there, the desktop to Finder |

public enum MacImageFrames {
    private static let held = Mutex([(session: String, frame: (id: String, geometry: MacScreenViewGeometry), isDefault: Bool)]())

    private static func record(_ frame: (id: String, geometry: MacScreenViewGeometry), turn: Turn, makeDefault: Bool) {
        let session = turn.session ?? ""
        held.withLock { held in
            held.append((session, frame, makeDefault))
            if held.count(where: { $0.session == session && $0.isDefault == makeDefault }) > 16,
               let oldest = held.firstIndex(where: { $0.session == session && $0.isDefault == makeDefault }) { held.remove(at: oldest) }
        }
    }

    public static func remember(_ geometry: MacScreenViewGeometry,
        id: String = "img-" + UUID().uuidString.prefix(8).lowercased(), turn: Turn) -> (fields: JSONValue, words: String) {
        remember(geometry, id: id, turn: turn, makeDefault: true)
    }

    package static func remember(_ geometry: MacScreenViewGeometry, id: String, turn: Turn, makeDefault: Bool) -> (
        fields: JSONValue, words: String) {
        record((id, geometry), turn: turn, makeDefault: makeDefault)
        let b = geometry.bounds, w = geometry.pixelWidth, h = geometry.pixelHeight
        func n(_ v: Double) -> String { unsafe v == v.rounded() ? String(Int(v)) : String(format: "%.2f", v) }
        var fields: [String: JSONValue] = [
            "id": .string(id), "width": .int(Int64(w)), "height": .int(Int64(h)),
            "screen": .object(["x": .double(b.x), "y": .double(b.y), "w": .double(b.w), "h": .double(b.h)]),
        ]
        fields["captured_at"] = geometry.capture.map { .string($0.timestamp) }
        return (.object(fields), "Image \(id) covers screen points (\(n(b.x)), \(n(b.y))) \(n(b.w))×\(n(b.h)). "
            + "mac.act at:{x,y} uses its \(w)×\(h) pixels directly.")
    }
    public static func app(at place: MacImagePlace?, turn: Turn) -> String? {
        guard let place, let geometry = frame(place.image, turn: turn)?.geometry,
              let point = geometry.screenPoint(imageX: place.at.x, imageY: place.at.y),
              !SystemMacVisualObstructionProbe.onSystemChrome(x: point.x, y: point.y),
              let shown = geometry.capture?.windows.filter({ $0.alpha > 0.05 && point.isInside($0.frame) }) else { return nil }
        let desktop = { (pid: pid_t) in NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.apple.finder" }
        guard let pid = (shown.first { $0.layer >= 0 } ?? shown.first { desktop($0.pid) })?.pid,
              let app = NSRunningApplication(processIdentifier: pid) else { return nil }
        return app.bundleIdentifier ?? app.localizedName
    }
    static func frame(_ id: String?, turn: Turn, context: MacOperationContext) -> (id: String, geometry: MacScreenViewGeometry)? {
        if let images = context.batchImages { return images[id ?? ""] }
        return frame(id, turn: turn)
    }
    public static func frame(_ id: String?, turn: Turn) -> (id: String, geometry: MacScreenViewGeometry)? {
        let session = turn.session ?? ""
        return held.withLock { held in
            held.last { entry in entry.session == session && (id.map { $0 == entry.frame.id } ?? entry.isDefault) }?.frame
        }
    }
}
