import ApplicationServices
import CoreGraphics
import Foundation
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `MacImageCapture+Provenance.swift` | Build image provenance and check captured target identity, after the act's own earlier steps too; where the look recognized a control at an image point, the app's own hit test there must find that control in the same frame, or the point is refused naming what is there now and, when one readable control like it is elsewhere in the window and a hit test at its center finds it, where it is now; a point where no control was recognized stays a coordinate; a drop's release asks only that the captured window is still there, with the windows its press raised set aside; a release over the window the drag moved or resized is not judged against the picture; a point on the system's chrome stands where the picture showed no window, and where the picture showed a window is refused when input there now reaches a process other than that window's owner |

extension MacImageCapture {
    init(windows: [MacVisualWindowRecord], capturedAt: Date = Date()) {
        self.init(capturedAt: capturedAt, windows: windows.map { window in
            Window(number: window.number, pid: window.ownerPID, layer: window.layer, alpha: window.alpha,
                   x: window.frame.x, y: window.frame.y, w: window.frame.w, h: window.frame.h)
        }, targets: nil)
    }

    public static func pointTargets(nodes: [MacAXNode], pid: Int32, deadline: Date,
                                    source: any MacAXActSource, context: MacOperationContext) -> [PointTarget] {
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

    func refusal(at point: MacPointerPosition, now: Date, carriedFrom start: MacPointerPosition? = nil, pressedOver: Set<Int>? = nil,
                 context: MacOperationContext) -> (code: String, reason: String)? {
        let age = now.timeIntervalSince(capturedAt)
        guard age >= 0, age <= MacLookFrameStore.ttlSeconds, !windows.isEmpty else {
            return (MacLookFrameStore.ResolveFailure.staleFrame.rawValue, "The image has no current capture evidence; look again with pixels:true.")
        }
        let captured = windows.map { window in
            MacVisualWindowRecord(number: window.number, ownerPID: window.pid, ownerName: "",
                                  layer: window.layer, frame: window.frame, alpha: window.alpha)
        }
        let unestablished: (code: String, reason: String) = (MacLookFrameStore.ResolveFailure.staleFrame.rawValue,
            "The image's window cannot be established at that point; look again with pixels:true.")
        let pointed = SystemMacVisualObstructionProbe.inputTop(in: captured, x: point.x, y: point.y)
        if start == nil, pressedOver == nil, SystemMacVisualObstructionProbe.onSystemChrome(x: point.x, y: point.y) {
            guard let pointed else { return nil }
            if let reached = SystemMacVisualObstructionProbe.hitPID(x: point.x, y: point.y), reached != pointed.ownerPID {
                let chrome = SystemMacVisualObstructionProbe.topmost(in: SystemMacVisualObstructionProbe.windows(), x: point.x, y: point.y)
                return ("window_drifted", "The captured window is covered at that point by "
                    + "\(chrome.map { "\($0.ownerName)'s window \($0.number)" } ?? "the system's own chrome"); look again with pixels:true.")
            }
        }
        guard pointed != nil || start != nil, let hitPID = SystemMacVisualObstructionProbe.hitPID(x: point.x, y: point.y) else {
            return unestablished
        }
        let dragLevel = Int(CGWindowLevelForKey(.draggingWindow))
        let live = SystemMacVisualObstructionProbe.windows().filter { window in
            pressedOver.map { $0.contains(window.number) || window.ownerPID != hitPID && window.layer != dragLevel } ?? true
        }
        guard let current = SystemMacVisualObstructionProbe.topmost(in: live.filter { $0.ownerPID == hitPID }, x: point.x, y: point.y) else {
            return (MacLookFrameStore.ResolveFailure.staleFrame.rawValue, "The current input window cannot be established; look again with pixels:true.")
        }
        let taken = start.flatMap { SystemMacVisualObstructionProbe.inputTop(in: captured, x: $0.x, y: $0.y) }
        if let taken, let now = SystemMacVisualObstructionProbe.windows().first(where: { $0.number == taken.number && $0.ownerPID == taken.ownerPID }),
           now.frame != taken.frame { return nil }
        let carried = taken.flatMap { window in
            window.number == current.number && window.ownerPID == current.ownerPID ? window : nil
        }
        guard let expected = carried ?? pointed else { return unestablished }
        guard current.number == expected.number, current.ownerPID == expected.ownerPID,
              current.frame == expected.frame || carried != nil else {
            func spoken(_ frame: MacAXFrame) -> String { "\(Int(frame.w))×\(Int(frame.h)) at \(Int(frame.x)),\(Int(frame.y))" }
            let what = current.number == expected.number
                ? "moved or resized from \(spoken(expected.frame)) to \(spoken(current.frame))"
                : "is covered at that point by \(current.ownerName)'s window \(current.number) (\(spoken(current.frame)))"
                    + (live.contains { $0.number == expected.number } ? ""
                        : SystemMacVisualObstructionProbe.windows(including: CGWindowID(expected.number)).isEmpty ? "; the captured window is gone"
                        : "; the captured window is not on the screen shown")
            return ("window_drifted", "The captured window \(what); look again with pixels:true.")
        }
        if carried != nil || pressedOver != nil { return nil }
        let regions = (targets ?? []).filter {
            $0.pid == expected.ownerPID && $0.windowNumber == expected.number && point.isInside($0.frame)
        }
        let known = regions.filter { $0.role != nil && $0.labelDigest != nil }
        let leaves = known.filter { region in !known.contains { $0.path.count > region.path.count && $0.path.starts(with: region.path) } }
        guard !leaves.isEmpty else { return nil }
        let source = SystemMacAXActSource()
        guard let hit = source.elementAtPosition(x: point.x, y: point.y, pid: hitPID, context: context) else {
            return (MacLookFrameStore.ResolveFailure.staleFrame.rawValue, "The control under the image point cannot be read; look again with pixels:true.")
        }
        guard leaves.contains(where: {
            $0.role == hit.role && $0.labelDigest == Self.labelDigest(hit.title) && MacAXWindowIdentity.rectsMatch($0.frame, hit.frame)
        }) else {
            return (MacLookFrameStore.ResolveFailure.staleFrame.rawValue, "The control the image showed at that point is not there now ("
                + Self.named(hit.role, hit.title) + " is); "
                + (moved(leaves, from: hit, pid: hitPID, source: source, context: context).map { $0 + ": act there or look again" } ?? "look again")
                + " with pixels:true.")
        }
        return nil
    }

    private func moved(_ leaves: [PointTarget], from hit: MacAXActTarget, pid: Int32, source: SystemMacAXActSource,
                       context: MacOperationContext) -> String? {
        guard let shown = leaves.first, let role = shown.role, let digest = shown.labelDigest,
              leaves.allSatisfy({ $0.role == role && $0.labelDigest == digest }) else { return nil }
        return MacAXExecutionLane.sync {
            guard let element = source.element(hit.handle),
                  let root = [kAXWindowRole, kAXSheetRole].contains(hit.role) ? element
                    : MacAXAttributeRead.copyElement(element, kAXWindowAttribute, context: context),
                  let read = try? MacAccessibilityReader.nativeSnapshot(in: root, searching: "the control the image showed", context: context)
            else { return nil }
            let (tree, snapshot) = read
            var found: [(label: String, frame: MacAXFrame)] = []
            for node in snapshot.nodes where node.attributes.role == role {
                guard let element = node.element.flatMap(tree.element) else { return nil }
                let label = MacAXAttributeRead.copyLabel(element, role: role, context: context)
                guard !label.unreadable else { return nil }
                if let identity = label.identity, Self.labelDigest(identity) == digest {
                    guard let frame = label.frame, [frame.x, frame.y, frame.w, frame.h].allSatisfy(\.isFinite) else { return nil }
                    found.append((label: identity, frame: frame))
                }
            }
            guard found.count == 1, let now = found.first, !MacAXWindowIdentity.rectsMatch(now.frame, shown.frame) else { return nil }
            let x = now.frame.x + now.frame.w / 2, y = now.frame.y + now.frame.h / 2
            guard let there = source.elementAtPosition(x: x, y: y, pid: pid, context: context), there.role == role,
                  Self.labelDigest(there.title) == digest, MacAXWindowIdentity.rectsMatch(there.frame, now.frame) else { return nil }
            return Self.named(nil, now.label) + " moved to screen point \(Int(x.rounded())),\(Int(y.rounded()))"
        }
    }

    private static func named(_ role: String?, _ label: String?) -> String {
        let text = MacActClosedLoop.receiptText(label).map { "\"\(String($0.prefix(60)))\"" }
        return [role, text].compactMap { $0 }.joined(separator: " ")
    }
}
