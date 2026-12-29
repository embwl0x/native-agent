import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MacImageCapture.swift` | Immutable captured image provenance and point targets, and the Dock's items a whole-screen picture showed; a picture of a window may hold the app's own pop-ups in front of it, and its targets belong to the window behind them. A control's native reference stays in memory only |

public struct MacImageCapture: Sendable, Equatable, Codable {
    struct Window: Sendable, Equatable, Codable {
        let number: Int
        let pid: Int32
        let layer: Int
        let alpha: Double
        let x: Double, y: Double, w: Double, h: Double
        var frame: MacAXFrame { MacAXFrame(x: x, y: y, w: w, h: h) }
        var record: MacVisualWindowRecord { .init(number: number, ownerPID: pid, ownerName: "", layer: layer, frame: frame, alpha: alpha, onScreen: true, shared: true) }
    }
    public struct PointTarget: Sendable, Equatable, Codable {
        struct Control: Sendable, Equatable {
            let element: MacAXNativeElementIdentity
            let window: MacAXWindowIdentity
            let pressable: Bool
        }
        private enum CodingKeys: String, CodingKey { case pid, role, labelDigest, x, y, w, h, path, windowNumber, identity }
        var control: Control? = nil
        let pid: Int32
        let role: String?
        let labelDigest: String?
        let x: Double, y: Double, w: Double, h: Double
        let path: [Int]
        var windowNumber: Int? = nil
        var identity: String? = nil
        var frame: MacAXFrame { MacAXFrame(x: x, y: y, w: w, h: h) }
    }
    public struct Docked: Sendable, Equatable, Codable {
        let title: String
        let url: String?
        let x: Double, y: Double, w: Double, h: Double
        var frame: MacAXFrame { MacAXFrame(x: x, y: y, w: w, h: h) }
        var center: MacPointerPosition? { MacPointerPosition(x: x + w / 2, y: y + h / 2) }

        init(title: String, url: String?, x: Double, y: Double, w: Double, h: Double) {
            self.title = title; self.url = url
            self.x = x; self.y = y; self.w = w; self.h = h
        }
        init?(_ json: JSONValue) {
            guard let fields = json.objectValue, let title = fields["title"]?.stringValue,
                  let x = fields["x"]?.doubleValue, let y = fields["y"]?.doubleValue,
                  let w = fields["w"]?.doubleValue, let h = fields["h"]?.doubleValue else { return nil }
            self.init(title: title, url: fields["url"]?.stringValue, x: x, y: y, w: w, h: h)
        }
        var json: JSONValue {
            .object(["title": .string(title), "url": url.map(JSONValue.string) ?? .null,
                     "x": .double(x), "y": .double(y), "w": .double(w), "h": .double(h)])
        }
    }
    let capturedAt: Date
    let windows: [Window]
    let targets: [PointTarget]?
    var docked: [Docked]? = nil
    private enum CodingKeys: String, CodingKey { case capturedAt, windows, targets, docked }
    var baseWindow: Int? = nil

    func isPopup(_ number: Int) -> Bool {
        guard let baseWindow, baseWindow != number else { return false }
        return windows.contains { $0.number == number }
    }

    public var timestamp: String { NativeTimestampFormat.plainZulu(capturedAt) }
    func inspected(number: Int?, frame: MacAXFrame) -> Window? {
        windows.first { $0.number == number && MacAXWindowIdentity.rectsMatch($0.frame, frame) }
    }
    func docking(_ items: [Docked]?) -> Self { var capture = self; capture.docked = items; return capture }

    public func recordingTargets(_ targets: [PointTarget]) -> Self {
        let owners = Set(targets.map(\.pid))
        let recorded = targets.map { target in
            var target = target
            target.windowNumber = windows.last { window in
                window.pid == target.pid && MacPointerPosition(x: target.x + target.w / 2, y: target.y + target.h / 2)
                    .map { $0.isInside(window.frame) } == true
            }?.number
            return target
        }
        return Self(capturedAt: capturedAt, windows: windows.filter { owners.contains($0.pid) }, targets: recorded, baseWindow: windows.last?.number)
    }

    public var json: JSONValue? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        return try? JSONValue.parse(data)
    }
}
