import Foundation
import CoreGraphics
import ApplicationServices
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MacControl+PointerPath.swift` | Bind a pointer path, check the live press and secure crossing, allow ordinary release and verify the actual drop |

extension MacControl {
    func inputPath(_ first: MacMouseEvent, plan: [MacHandStep], target: MacAXActTarget?,
                           context: MacOperationContext) -> MacFourVerbs.PointerPath? {
        guard let pid = actingPID(context: context),
              let acts = accessibilityActSource(context: context) as? SystemMacAXActSource,
              var window = acts.focusedWindow(pid: pid, context: context)?.identity,
              let native = window.nativeWindow, let start = MacPointerPosition(x: first.x, y: first.y) else { return nil }
        if let observed = context.sightedHandWindow {
            guard observed.nativeWindow == native else { return nil }
            window = observed
        } else {
            window.document = MacAXExecutionLane.sync { try? MacAXWindowIdentity.readDocument(native.element, context: context) }
        }
        func aim(_ point: MacPointerPosition) -> MacFourVerbs.PointerAim? {
            guard let hit = target ?? acts.elementAtPosition(x: point.x, y: point.y, pid: pid, context: context),
                  let element = acts.element(hit.handle), let frame = hit.frame else { return nil }
            return .init(window: window, target: .init(identity: .init(element: element), frame: frame, role: hit.role, label: hit.title,
                selected: nil))
        }
        guard let source = aim(start) else { return nil }
        if case .mouse(let last)? = plan.last, last.x != first.x || last.y != first.y {
            guard let end = MacPointerPosition(x: last.x, y: last.y), let destination = aim(end) else { return nil }
            return .init(source: source, start: start, destination: destination, end: end)
        }
        return .init(source: source, start: start, destination: nil, end: nil)
    }

    func emissionRefusal(_ path: MacFourVerbs.PointerPath?, step: MacHandStep, action: String, context: MacOperationContext) -> MacControlResult? {
        if step.pointerEvent?.phase == .up { return nil }
        guard let path, let event = step.pointerEvent else { return injectionRefusal(action: action, error: "target_point_obstructed") }
        if let error = pointerRefusal(path, event: event, context: context) {
            return injectionRefusal(action: action, error: error)
        }
        guard context.seat == nil else { return nil }
        let windows = [path.destination?.window, path.source.window].compactMap { $0 }
        if windows.isEmpty, path.source.target == nil, SystemMacVisualObstructionProbe.onSystemChrome(x: event.x, y: event.y) { return nil }
        guard let window = windows.first,
              let focused = MacAXWindowIdentity.Focus.read(pid: window.pid, context: context)?.window,
              windows.contains(where: { $0.pid == window.pid && $0.nativeWindow == focused }) else {
            return injectionRefusal(action: action, error: "front_window_changed", extra: ["guidance": .string(
                "front_window_changed: the window I looked at is no longer its app's focused window, or its identity could not be re-established"
                    + " (a new document can change identity as it settles). This step was not sent.")])
        }
        return nil
    }

    func pointerRefusal(_ path: MacFourVerbs.PointerPath, event: MacMouseEvent, dropping: Bool = false, context: MacOperationContext) -> String? {
        let covered = "target_point_obstructed"
        let changed = "front_window_changed"
        let secure = MacCrossAppDrag.secureCrossingReason
        guard let point = MacPointerPosition(x: event.x, y: event.y) else { return covered }
        let aims = [path.source] + (path.destination.map { [$0] } ?? [])
        let source = accessibilitySource(context: context) as? SystemMacAXElementSource
        let acts = accessibilityActSource(context: context) as? SystemMacAXActSource
        let context = path.destination == nil ? context : context.with(\.seesAsPerson, false)
        let dragging = path.destination != nil
        return MacAXExecutionLane.sync {
            func sameSize(_ lhs: MacAXFrame?, _ rhs: MacAXFrame?) -> Bool {
                guard let lhs, let rhs else { return false }
                return abs(lhs.w - rhs.w) <= MacAXWindowIdentity.rectTolerance && abs(lhs.h - rhs.h) <= MacAXWindowIdentity.rectTolerance
            }
            func carried(_ window: MacAXWindowIdentity?) -> Bool {
                guard let window, let native = window.nativeWindow,
                      sameSize(try? MacAXAttributeRead.checkedFrame(native.element, context: context), window.frame) else { return false }
                return window.holdsDocument(context: context)
            }
            func check(_ aim: MacFourVerbs.PointerAim, at point: MacPointerPosition, pictured: Int?, moving: Bool = false) -> String? {
                if context.seat == nil, aim.target == nil, !dragging, SystemMacVisualObstructionProbe.onSystemChrome(x: point.x, y: point.y) { return nil }
                guard let window = aim.window, let native = window.nativeWindow,
                      window.isCurrent(context: context) || moving && carried(window),
                      !aim.requiresTarget || aim.target != nil else { return changed }
                let top: MacVisualWindowRecord? = if !moving, context.seat == nil { SystemMacVisualObstructionProbe.inputTop(in: SystemMacVisualObstructionProbe.windows(), x: point.x, y: point.y) }
                    else if !moving, let seat = context.seat, window.pid == seat.pid { seat.top(at: CGPoint(x: point.x, y: point.y)) }
                    else { SystemMacVisualObstructionProbe.topmost(in: SystemMacVisualObstructionProbe.windows().filter { $0.ownerPID == window.pid }, x: point.x, y: point.y) }
                if aim.target == nil, let top, top.number == pictured, top.ownerPID == window.pid || context.seat != nil,
                   !MacAXWindowIdentity.rectsMatch(top.frame, window.frame) { return nil }
                guard let top else { return covered }
                if top.ownerPID != window.pid {
                    var owner: Int32 = 0
                    guard context.seat?.pid == window.pid, let target = aim.target,
                          unsafe AXUIElementGetPid(target.identity.element, &owner) == .success, owner == top.ownerPID else { return covered }
                }
                guard let acts,
                      let hit = acts.elementAtPosition(x: point.x, y: point.y, pid: window.pid, context: context),
                      var element = acts.element(hit.handle) else {
                    return pictured != nil && aim.target == nil && MacAXWindowIdentity.rectsMatch(top.frame, window.frame) ? nil : covered
                }
                var hasTarget = aim.target == nil
                func holds(_ now: MacAXFrame?, _ then: MacAXFrame) -> Bool { moving ? sameSize(now, then) : now == then }
                func answers(_ element: AXUIElement, _ target: MacFourVerbs.NativeTarget) -> Bool {
                    let role = MacAXAttributeRead.copyString(element, kAXRoleAttribute, context: context)
                    let label = role.map { MacAXAttributeRead.copyLabel(element, role: $0, context: context) }
                    return role == target.role && holds(label?.frame, target.frame)
                        && label?.identity == target.label
                        && (context.looking || (try? MacAXAttributeRead.checkedEnabled(element, context: context)) != false)
                }
                if !hasTarget, let target = aim.target, moving || point.isInside(target.frame) {
                    let stoppedAt = MacAXNativeElementIdentity(element: element)
                    var ancestor = MacAXAttributeRead.parent(target.identity.element, context: context)
                    for _ in 0...MacAXLimits.hardMaxDepth {
                        guard let current = ancestor else { break }
                        if MacAXNativeElementIdentity(element: current) == stoppedAt {
                            guard answers(target.identity.element, target) else { return covered }
                            hasTarget = true
                            break
                        }
                        ancestor = MacAXAttributeRead.parent(current, context: context)
                    }
                }
                for _ in 0...MacAXLimits.hardMaxDepth {
                    let identity = MacAXNativeElementIdentity(element: element)
                    if path.destination != nil {
                        guard let role = MacAXAttributeRead.copyString(element, kAXRoleAttribute, context: context) else { return covered }
                        let subrole = MacAXAttributeRead.copyString(element, kAXSubroleAttribute, context: context)
                        let label = MacAXAttributeRead.copyLabel(element, role: role, context: context).identity
                        if MacScreenViewBuilder.isSecretField(role: role, subrole: subrole, label: label) { return secure }
                    }
                    if let target = aim.target, identity == target.identity {
                        guard answers(element, target) else { return covered }
                        hasTarget = true
                    }
                    if identity == native { return hasTarget ? nil : covered }
                    guard let parent = MacAXAttributeRead.parent(element, context: context) else { return covered }
                    element = parent
                }
                return covered
            }
            if event.phase == .down || event.phase == .move {
                if let refusal = check(path.source, at: path.start, pictured: path.picture?.start) { return refusal }
                if let destination = path.destination, let end = path.end {
                    if let refusal = check(destination, at: end, pictured: path.picture?.end) { return refusal }
                    guard let source else { return secure }
                    let deadline = min(context.wallDate ?? .distantFuture, Date().addingTimeInterval(MacAXLimits.readSeconds))
                    var inspected: [MacAXNativeElementIdentity] = []
                    for aim in aims {
                        guard let window = aim.window, let native = window.nativeWindow, let bounds = window.frame else { return changed }
                        guard !inspected.contains(native) else { continue }
                        inspected.append(native)
                        let geometry = MacScreenViewGeometry(bounds: bounds, pixelWidth: 1, pixelHeight: 1)
                        guard let nodes = try? MacScreenViewTextRedaction.inspectSecretFields(source: source, root: source.mint(native.element),
                                  deadline: deadline, context: context),
                              let secrets = MacScreenViewTextRedaction.secretFrames(nodes: nodes, geometry: geometry,
                                  deadline: deadline, context: context),
                              MacRegionAim.pathIsClear(from: path.start, to: end, excluding: secrets) else { return secure }
                    }
                    if let refusal = check(destination, at: end, pictured: path.picture?.end) { return refusal }
                    return check(path.source, at: path.start, pictured: path.picture?.start)
                }
            } else if dropping, event.phase == .up, let destination = path.destination {
                return check(destination, at: point, pictured: path.picture?.end, moving: true)
            }
            return nil
        }
    }
}
