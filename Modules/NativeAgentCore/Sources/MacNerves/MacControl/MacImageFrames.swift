import Foundation
import NativeAgentCore
import PersistenceCore
import Synchronization
import NativeAgentShared
// Blueprint: | `MacImageFrames.swift` | Hold image geometry by image and session identity |

/// Use each delivered picture’s measured geometry so image points map to real hand targets without assumed Retina scale. Random ids and per-session
/// retention refuse old or foreign images; hands recheck captured window and control identity.
public enum MacImageFrames {
    private static let held = Mutex([(id: String, session: String, geometry: MacScreenViewGeometry)]())
    public static func remember(_ geometry: MacScreenViewGeometry, id: String = "img-" + UUID().uuidString.prefix(8).lowercased(), turn: Turn) -> (
        fields: JSONValue,
        words: String) {
        let session = turn.session ?? ""
        held.withLock { held in
            held.append((id, session, geometry))
            if held.count(where: { $0.session == session }) > 16,
               let oldest = held.firstIndex(where: { $0.session == session }) { held.remove(at: oldest) }
        }
        let b = geometry.bounds, w = geometry.pixelWidth, h = geometry.pixelHeight
        func n(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%.2f", v) }
        var fields: [String: JSONValue] = [
            "id": .string(id), "width": .int(Int64(w)), "height": .int(Int64(h)),
            "screen": .object(["x": .double(b.x), "y": .double(b.y), "w": .double(b.w), "h": .double(b.h)]),
        ]
        fields["captured_at"] = geometry.capture.map { .string(NativeTimestampFormat.plainZulu($0.capturedAt)) }
        return (.object(fields), "Image \(id) is \(w)×\(h) px covering screen points (\(n(b.x)), \(n(b.y))) \(n(b.w))×\(n(b.h)): "
            + "a point (ix, iy) in this image is screen point (\(n(b.x)) + ix*\(n(b.w))/\(w), \(n(b.y)) + iy*\(n(b.h))/\(h)); "
            + "no Retina factor to apply. act at:{x,y} takes this image's pixels as they are.")
    }
    public static func frame(_ id: String?, turn: Turn) -> (id: String, geometry: MacScreenViewGeometry)? {
        let session = turn.session ?? ""
        return held.withLock { held in
            held.last { $0.session == session && (id == nil || $0.id == id) }
        }.map { ($0.id, $0.geometry) }
    }
}
