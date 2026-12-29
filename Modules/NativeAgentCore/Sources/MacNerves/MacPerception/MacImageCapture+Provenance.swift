import ApplicationServices
import CoreGraphics
import Foundation
import Synchronization
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `MacImageCapture+Provenance.swift` | Follow a pictured window without resizing. A click follows a pressable control by native identity, window, document, role, label, size and hit at the same offset outside rows. Check the point at each input and retain the window reading only for a proven button down. After an earlier step a renamed control can be known by native identity or in place by app identifier. A coordinate with no recognized control stays a coordinate |

extension MacImageCapture {
    init(windows: [MacVisualWindowRecord], capturedAt: Date = Date()) {
        self.init(capturedAt: capturedAt, windows: windows.map { window in
            Window(number: window.number, pid: window.ownerPID, layer: window.layer, alpha: window.alpha,
                   x: window.frame.x, y: window.frame.y, w: window.frame.w, h: window.frame.h)
        }, targets: nil)
    }

    public static func pointTargets(nodes: [MacAXNode], pid: Int32, window: MacAXWindowIdentity?, deadline: Date,
                                    source: any MacAXActSource, context: MacOperationContext) -> [PointTarget] {
        let hitDeadline = min(deadline, Date().addingTimeInterval(min(0.75, max(0, deadline.timeIntervalSinceNow / 4))))
        return context.holding(\.readDeadline, hitDeadline) { context in
            var seen = Set<MacAXFrame>()
            var hits: [MacAXFrame: MacAXActTarget] = [:]
            let rows = Set(nodes.filter { MacLookHandle.contentIdentityRoles.contains($0.attributes.role) }.map(\.path))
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
                let isInRow = (0...node.path.count).contains { rows.contains(Array(node.path.prefix($0))) }
                var control: PointTarget.Control?
                if !isInRow, let window, let verified,
                   let element = (source as? SystemMacAXActSource)?.element(verified.handle) {
                    control = .init(element: .init(element: element), window: window,
                                    pressable: verified.enabled == true && verified.actions.contains(kAXPressAction))
                }
                return PointTarget(control: control, pid: pid, role: verified?.role,
                    labelDigest: labelDigest(verified?.title),
                    x: frame.x, y: frame.y, w: frame.w, h: frame.h, path: node.path,
                    identity: isInRow ? nil : verified.flatMap { identity(of: $0, in: source, context: context) })
            }
        }
    }

    private static func labelDigest(_ label: String?) -> String? {
        guard let label, !label.isEmpty else { return nil }
        return SHA256Hex.of(Data(label.utf8))
    }

    private static func identity(of target: MacAXActTarget, in source: any MacAXActSource, context: MacOperationContext) -> String? {
        let given: String? = MacAXExecutionLane.sync {
            (source as? SystemMacAXActSource)?.element(target.handle).flatMap { MacAXAttributeRead.copyString($0, kAXIdentifierAttribute, context: context) }
        }
        return given.flatMap { $0.hasPrefix("_NS:") ? nil : labelDigest($0) }
    }

    private static func standsOutsideRows(_ target: MacAXActTarget, in source: SystemMacAXActSource,
                                          window: MacAXNativeElementIdentity? = nil, context: MacOperationContext) -> Bool {
        MacAXExecutionLane.sync {
            guard var element = source.element(target.handle) else { return false }
            for _ in 0..<MacAXLimits.deepPageMaxDepth {
                guard let role = try? MacAXAttributeRead.checkedText(element, kAXRoleAttribute, context: context), !role.isEmpty,
                      !MacLookHandle.contentIdentityRoles.contains(role) else { return false }
                if let window, MacAXNativeElementIdentity(element: element) == window { return true }
                if [kAXWindowRole, kAXApplicationRole].contains(role) { return window == nil }
                guard let above = MacAXAttributeRead.parent(element, context: context) else { return false }
                element = above
            }
            return false
        }
    }

    func followed() -> Self {
        let live = Dictionary(SystemMacVisualObstructionProbe.windows(everywhere: true).map { ($0.number, $0) }) { first, _ in first }
        let now = windows.map { window -> Window in
            guard let current = live[window.number], current.ownerPID == window.pid,
                  current.frame.w == window.w, current.frame.h == window.h else { return window }
            return Window(number: window.number, pid: window.pid, layer: window.layer, alpha: window.alpha,
                          x: current.frame.x, y: current.frame.y, w: window.w, h: window.h)
        }
        guard now != windows else { return self }
        let moved = targets?.map { target -> PointTarget in
            guard let index = windows.firstIndex(where: { $0.number == target.windowNumber }) else { return target }
            return PointTarget(control: target.control, pid: target.pid, role: target.role, labelDigest: target.labelDigest,
                               x: target.x + now[index].x - windows[index].x, y: target.y + now[index].y - windows[index].y,
                               w: target.w, h: target.h, path: target.path, windowNumber: target.windowNumber, identity: target.identity)
        }
        return Self(capturedAt: capturedAt, windows: now, targets: moved, docked: docked, baseWindow: baseWindow)
    }

    func window(at point: MacPointerPosition) -> Int? {
        SystemMacVisualObstructionProbe.inputTop(in: windows.map(\.record), x: point.x, y: point.y)?.number
    }

    func follow(_ point: MacPointerPosition, to capture: Self) -> (point: MacPointerPosition, window: Int?) {
        guard let number = window(at: point), let index = windows.firstIndex(where: { $0.number == number }) else { return (point, nil) }
        return (MacPointerPosition(x: point.x + capture.windows[index].x - windows[index].x,
                                   y: point.y + capture.windows[index].y - windows[index].y) ?? point, number)
    }

    private func controls(at point: MacPointerPosition, in number: Int, pid: Int32) -> [PointTarget] {
        let known = (targets ?? []).filter {
            $0.pid == pid && $0.windowNumber == number && $0.role != nil && $0.labelDigest != nil && point.isInside($0.frame)
        }
        return known.filter { region in !known.contains { $0.path.count > region.path.count && $0.path.starts(with: region.path) } }
    }

    final class Click: Sendable {
        let target: PointTarget
        let frame: MacAXFrame
        let point: MacPointerPosition
        let proven = Mutex<MacWindowThing?>(nil)

        init(target: PointTarget, frame: MacAXFrame, point: MacPointerPosition) {
            self.target = target
            self.frame = frame
            self.point = point
        }

        func pressed(in before: MacFourVerbs.Sighting) -> (target: MacFourVerbs.ActTarget, was: MacWindowThing)? {
            guard let was = proven.withLock({ $0 }), let control = target.control,
                  before.pid == target.pid, before.window?.nativeWindow == control.window.nativeWindow,
                  before.window?.document == control.window.document else { return nil }
            let hits = before.targets.filter { candidate in
                guard !candidate.isPlaced, !candidate.physicalOnly, !candidate.regionOnly, !candidate.secret,
                      candidate.enabled == true, let path = candidate.sourceAXPath, let native = before.nativeTargets[path] else { return false }
                return native.identity == control.element && native.frame == frame && native.role == target.role
                    && MacImageCapture.labelDigest(native.label) == target.labelDigest
            }
            guard hits.count == 1, let hit = hits.first else { return nil }
            return (hit, was)
        }
    }

    func click(at point: MacPointerPosition, in number: Int?, context: MacOperationContext) -> Click? {
        guard let number, let seat = context.seat, seat.window == number,
              (0...MacLookFrameStore.ttlSeconds).contains(Date().timeIntervalSince(capturedAt)) else { return nil }
        let leaves = controls(at: point, in: number, pid: seat.pid)
        guard leaves.count == 1, let shown = leaves.first, let control = shown.control, control.pressable else { return nil }
        let frame = MacAXExecutionLane.sync {
            try? MacAXAttributeRead.checkedFrame(control.element.element, context: context)
        }
        guard let frame, frame.w == shown.w, frame.h == shown.h else { return nil }
        if frame == shown.frame { return Click(target: shown, frame: frame, point: point) }
        guard let moved = MacPointerPosition(x: frame.x + (point.x - shown.x), y: frame.y + (point.y - shown.y)) else { return nil }
        return Click(target: shown, frame: frame, point: moved)
    }

    func refusal(at point: MacPointerPosition, in number: Int?, now: Date, context: MacOperationContext,
                 click: Click? = nil, pressing: MacThingWatch? = nil) -> (code: String, reason: String)? {
        let age = now.timeIntervalSince(capturedAt)
        guard age >= 0, age <= MacLookFrameStore.ttlSeconds, !windows.isEmpty else {
            return (MacLookFrameStore.ResolveFailure.staleFrame.rawValue, "The image has no current capture evidence; look again with pixels:true.")
        }
        let unestablished: (code: String, reason: String) = (MacLookFrameStore.ResolveFailure.staleFrame.rawValue,
            "The image's window cannot be established at that point; look again with pixels:true.")
        let pointed = windows.first { $0.number == number }
        let seat = context.seat.flatMap { $0.leavesToTheSystem(CGPoint(x: point.x, y: point.y)) ? nil : $0 }
        if seat == nil, SystemMacVisualObstructionProbe.onSystemChrome(x: point.x, y: point.y) {
            guard let pointed else { return nil }
            if let reached = SystemMacVisualObstructionProbe.hitPID(x: point.x, y: point.y), reached != pointed.pid {
                let chrome = SystemMacVisualObstructionProbe.topmost(in: SystemMacVisualObstructionProbe.windows(), x: point.x, y: point.y)
                return ("window_drifted", "The captured window is covered at that point by "
                    + "\(chrome.map { "\($0.ownerName)'s window \($0.number)" } ?? "the system's own chrome"); look again with pixels:true.")
            }
        }
        guard let expected = pointed else { return unestablished }
        let screen = seat == nil ? SystemMacVisualObstructionProbe.windows() : nil
        let found: MacVisualWindowRecord? = if let seat { seat.top(at: CGPoint(x: point.x, y: point.y)) }
            else if let screen, let hit = SystemMacVisualObstructionProbe.hitPID(x: point.x, y: point.y) {
                SystemMacVisualObstructionProbe.topmost(in: screen.filter { $0.ownerPID == hit }, x: point.x, y: point.y)
            } else { nil }
        guard let current = found else {
            return (MacLookFrameStore.ResolveFailure.staleFrame.rawValue, "The current input window cannot be established; look again with pixels:true.")
        }
        guard current.number == expected.number, current.ownerPID == expected.pid, current.frame == expected.frame else {
            func spoken(_ frame: MacAXFrame) -> String { "\(Int(frame.w))×\(Int(frame.h)) at \(Int(frame.x)),\(Int(frame.y))" }
            let what = current.number == expected.number
                ? "moved or resized from \(spoken(expected.frame)) to \(spoken(current.frame))"
                : "is covered at that point by \(current.ownerName)'s window \(current.number) (\(spoken(current.frame)))"
                    + ((screen ?? SystemMacVisualObstructionProbe.windows()).contains { $0.number == expected.number } ? ""
                        : SystemMacVisualObstructionProbe.windows(including: CGWindowID(expected.number)).isEmpty ? "; the captured window is gone"
                        : "; the captured window is not on the screen shown")
            return ("window_drifted", "The captured window \(what); look again with pixels:true.")
        }
        let leaves = click.map { [$0.target] } ?? controls(at: point, in: expected.number, pid: expected.pid)
        guard !leaves.isEmpty else { return nil }
        let source = SystemMacAXActSource()
        guard let hit = source.elementAtPosition(x: point.x, y: point.y, pid: current.ownerPID, context: context) else {
            return (MacLookFrameStore.ResolveFailure.staleFrame.rawValue, "The control under the image point cannot be read; look again with pixels:true.")
        }
        let label = Self.labelDigest(hit.title)
        let mayRename = context.afterOwnStep && label != nil && hit.enabled != false
        func sameControl(_ shown: PointTarget) -> Bool {
            guard let control = shown.control, let window = control.window.nativeWindow, window == seat?.element,
                  let element = source.element(hit.handle), MacAXNativeElementIdentity(element: element) == control.element,
                  control.window.holdsDocument(context: context),
                  Self.standsOutsideRows(hit, in: source, window: window, context: context) else { return false }
            return shown.identity == Self.identity(of: hit, in: source, context: context)
        }
        if let click, click.frame != click.target.frame || pressing != nil {
            let shown = click.target
            if seat?.window == expected.number, seat?.pid == expected.pid, click.point == point,
               point.isInside(click.frame), hit.frame == click.frame, hit.role == shown.role, hit.enabled == true,
               hit.actions.contains(kAXPressAction), label == shown.labelDigest || mayRename,
               sameControl(shown) {
                if label == shown.labelDigest, let pressing, pressing.pid == shown.pid,
                   pressing.before.window.value == seat?.element, pressing.before.file != .unread {
                    click.proven.withLock { $0 = pressing.before }
                }
                return nil
            }
            if click.frame != shown.frame {
                return (MacLookFrameStore.ResolveFailure.staleFrame.rawValue, "I couldn't confirm the same control at its new position. Look again with pixels:true.")
            }
        }
        let here = leaves.filter { $0.role == hit.role && MacAXWindowIdentity.rectsMatch($0.frame, hit.frame) }
        if here.contains(where: { $0.labelDigest == label }) { return nil }
        if mayRename, here.contains(where: sameControl) { return nil }
        let isRenamed = mayRename && here.contains { $0.identity != nil }
            && Self.identity(of: hit, in: source, context: context).map { identity in here.contains { $0.identity == identity } } == true
            && Self.standsOutsideRows(hit, in: source, context: context)
        guard isRenamed else {
            return (MacLookFrameStore.ResolveFailure.staleFrame.rawValue, "The control the image showed at that point is not there now ("
                + Self.named(hit.role, hit.title) + " is); "
                + (moved(leaves, from: hit, pid: current.ownerPID, source: source, context: context).map { $0 + ": act there or look again" } ?? "look again")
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
