import CoreGraphics
import Foundation
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `MacImageCapture+Provenance.swift` | Build image provenance and check captured target identity |

extension MacImageCapture {
    init(windows: [MacVisualWindowRecord], capturedAt: Date = Date()) {
        self.init(capturedAt: capturedAt, windows: windows.map { window in
            Window(number: window.number, pid: window.ownerPID, layer: window.layer, alpha: window.alpha,
                   x: window.frame.x, y: window.frame.y, w: window.frame.w, h: window.frame.h)
        }, targets: nil)
    }

    /// Use the complete AX walk for regions and hit-test identity for ownership; never put field values or raw captions in image metadata.
    public static func pointTargets(nodes: [MacAXNode], pid: Int32, deadline: Date,
                                    source: any MacAXActSource, context: MacOperationContext) -> [PointTarget] {
        // Cap hit reads at 750 ms and a quarter of the remaining read budget so post-capture secret inspection still has time.
        let hitDeadline = min(deadline, Date().addingTimeInterval(min(0.75, max(0, deadline.timeIntervalSinceNow / 4))))
        return context.holding(\.readDeadline, hitDeadline) { context in
            var seen = Set<MacAXFrame>()
            var hits: [MacAXFrame: MacAXActTarget] = [:]
            let ordered = nodes.sorted {
                let lhs = $0.attributes.title?.isEmpty == false, rhs = $1.attributes.title?.isEmpty == false
                if lhs != rhs { return lhs }
                return ($0.attributes.frame.map { $0.w * $0.h } ?? .infinity)
                    < ($1.attributes.frame.map { $0.w * $0.h } ?? .infinity)
            }
            return ordered.compactMap { node in
                guard let frame = node.attributes.frame, frame.w > 0, frame.h > 0,
                      [frame.x, frame.y, frame.w, frame.h].allSatisfy(\.isFinite) else { return nil }
                let x = frame.x + frame.w / 2, y = frame.y + frame.h / 2
                if seen.insert(frame).inserted, node.attributes.title?.isEmpty == false
                    && Date() < hitDeadline && !Task.isCancelled
                    && SystemMacVisualObstructionProbe.hitPID(x: x, y: y) == pid {
                    hits[frame] = source.elementAtPosition(x: x, y: y, pid: pid, context: context)
                }
                let hit = hits[frame]
                // A centre that hits a child cannot vouch for its entire parent.
                let verified = hit?.frame == frame && hit?.role == node.attributes.role
                    && hit?.title == node.attributes.title ? hit : nil
                return PointTarget(pid: pid, role: verified?.role,
                    labelDigest: labelDigest(verified?.title),
                    x: frame.x, y: frame.y, w: frame.w, h: frame.h, path: node.path)
            }
        }
    }

    private static func labelDigest(_ label: String?) -> String? {
        guard let label, !label.isEmpty else { return nil }
        return SHA256Hex.of(Data(label.utf8))
    }

    func refusal(at point: MacPointerPosition, now: Date, context: MacOperationContext) -> (code: String, reason: String)? {
        let age = now.timeIntervalSince(capturedAt)
        guard age >= 0, age <= MacLookFrameStore.ttlSeconds, !windows.isEmpty else {
            return (MacLookFrameStore.ResolveFailure.staleFrame.rawValue, "The image has no current capture evidence; look again with pixels:true.")
        }
        let captured = windows.map { window in
            MacVisualWindowRecord(number: window.number, ownerPID: window.pid, ownerName: "",
                                  layer: window.layer, frame: window.frame, alpha: window.alpha)
        }
        guard let expected = SystemMacVisualObstructionProbe.topmost(in: captured, x: point.x, y: point.y),
              let hitPID = SystemMacVisualObstructionProbe.hitPID(x: point.x, y: point.y) else {
            return (MacLookFrameStore.ResolveFailure.staleFrame.rawValue,
                "The image's window cannot be established at that point; look again with pixels:true.")
        }
        let live = SystemMacVisualObstructionProbe.windows()
        // AX input ownership corrects input-transparent window backings through the shared obstruction rule.
        guard let current = SystemMacVisualObstructionProbe.topmost(in: live.filter { $0.ownerPID == hitPID }, x: point.x, y: point.y) else {
            return (MacLookFrameStore.ResolveFailure.staleFrame.rawValue, "The current input window cannot be established; look again with pixels:true.")
        }
        guard current.number == expected.number, current.ownerPID == expected.ownerPID,
              current.frame == expected.frame else {
            func spoken(_ frame: MacAXFrame) -> String { "\(Int(frame.w))×\(Int(frame.h)) at \(Int(frame.x)),\(Int(frame.y))" }
            let what = current.number == expected.number
                ? "moved or resized from \(spoken(expected.frame)) to \(spoken(current.frame))"
                : "is covered at that point by \(current.ownerName)'s window \(current.number) (\(spoken(current.frame)))"
                    + (live.contains { $0.number == expected.number } ? ""
                        : SystemMacVisualObstructionProbe.windows(including: CGWindowID(expected.number)).isEmpty ? "; the captured window is gone"
                        : "; the captured window is not on the screen shown")
            return ("window_drifted", "The captured window \(what); look again with pixels:true.")
        }
        // Resolve within the captured top owner only; masked or unavailable inner regions cannot borrow another layer’s control identity.
        let regions = (targets ?? []).filter {
            $0.pid == expected.ownerPID && $0.windowNumber == expected.number && point.isInside($0.frame)
        }
        // Canvases and games may lack named controls; checked window identity still permits pixel pointing.
        guard let area = regions.map({ $0.w * $0.h }).min() else { return nil }
        let narrowest = regions.filter { $0.w * $0.h == area }
        guard let target = narrowest.first, let role = target.role, let label = target.labelDigest else { return nil }
        guard narrowest.allSatisfy({ $0 == target }), regions.allSatisfy({ target.path.starts(with: $0.path) }) else {
            return (MacLookFrameStore.ResolveFailure.staleFrame.rawValue,
                "The captured control identity is ambiguous at that point; look again with pixels:true.")
        }
        guard let hit = defaultMacAXActSource().elementAtPosition(x: point.x, y: point.y, pid: hitPID, context: context) else {
            return (MacLookFrameStore.ResolveFailure.staleFrame.rawValue, "The control under the image point cannot be read; look again with pixels:true.")
        }
        guard hit.role == role, Self.labelDigest(hit.title) == label, hit.frame == target.frame else {
            return (MacLookFrameStore.ResolveFailure.staleFrame.rawValue, "The control under the image point changed; look again with pixels:true.")
        }
        return nil
    }
}
