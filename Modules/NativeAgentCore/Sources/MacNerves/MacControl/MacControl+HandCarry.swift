import Foundation
import CoreGraphics
import ApplicationServices
import NativeAgentCore
// Blueprint: | `MacControl+HandCarry.swift` | `MacHandCarry`: a drag pressed on a window's title text takes the bar at its nearest open point, keeping the asked travel; a drag pressed on a window's title area confirms the window follows the pointer while the button is down, releases where the window lands; a drag of anything else is let go once the app shows its drag in flight (a new window at the dragging level), read at frame pace for up to 36 frames, and moves onto the drop point once more if it had to wait as asked, and judges the act by the window's travel |

final class MacHandCarry {
    let window: MacVisualWindowRecord
    let press: MacMouseEvent
    let release: MacMouseEvent
    private var previous: MacMouseEvent?
    private var lost: (x: Double, y: Double)?
    private var broken = false
    private var released = false

    init(window: MacVisualWindowRecord, press: MacMouseEvent, release: MacMouseEvent) {
        self.window = window
        self.press = press
        self.release = release
    }

    var carried: Bool { lost != nil && !broken }
    private var asked: (x: Double, y: Double) { (release.x - press.x, release.y - press.y) }

    func frame() -> MacAXFrame? {
        SystemMacVisualObstructionProbe.windows(including: CGWindowID(clamping: window.number))
            .first { $0.number == window.number && $0.ownerPID == window.ownerPID }?.frame
    }

    private func travel(_ frame: MacAXFrame?) -> (x: Double, y: Double)? {
        guard let frame, frame.w == window.frame.w, frame.h == window.frame.h else { return nil }
        return (frame.x - window.frame.x, frame.y - window.frame.y)
    }

    private static func along(_ moved: Double, _ pointer: Double) -> Bool {
        moved == 0 || pointer != 0 && (moved > 0) == (pointer > 0)
    }

    private static func follows(_ moved: Double, _ pointer: Double) -> Bool {
        along(moved, pointer) && abs(moved) <= abs(pointer) + 1
    }

    func sample(before step: MacHandStep) -> Bool {
        guard !released, !broken, case .mouse(let event) = step else { return false }
        if let previous, previous.phase != .down {
            let pointer = (x: previous.x - press.x, y: previous.y - press.y)
            if let moved = travel(frame()) {
                if moved.x != 0 || moved.y != 0 {
                    if Self.follows(moved.x, pointer.x), Self.follows(moved.y, pointer.y) {
                        let short = (x: pointer.x - moved.x, y: pointer.y - moved.y)
                        lost = lost.map { (x: abs(short.x) < abs($0.x) ? short.x : $0.x, y: abs(short.y) < abs($0.y) ? short.y : $0.y) } ?? short
                    } else { broken = true }
                }
            } else { broken = true }
        }
        previous = event
        released = event.phase == .up
        return released
    }

    func extending(landed frame: MacAXFrame?) -> [MacHandStep]? {
        guard carried, let lost, let moved = travel(frame),
              Self.follows(moved.x, asked.x), Self.follows(moved.y, asked.y) else { return nil }
        func slack(_ asked: Double, _ moved: Double, _ lost: Double) -> Double? {
            let short = asked - moved
            guard short == 0 || Self.along(short, asked) && abs(short) <= abs(lost) + 1 else { return nil }
            return short
        }
        guard let dx = slack(asked.x, moved.x, lost.x), let dy = slack(asked.y, moved.y, lost.y), dx != 0 || dy != 0 else { return nil }
        let points = (1...MacHandRepertoire.minimumDragSteps).map { index in
            let progress = Double(index) / Double(MacHandRepertoire.minimumDragSteps)
            return CGPoint(x: release.x + dx * progress, y: release.y + dy * progress)
        }
        guard let screen = Self.display(release.x, release.y), points.allSatisfy({ Self.display($0.x, $0.y) == screen }) else { return nil }
        let moves: [MacHandStep] = points.map {
            .mouse(MacMouseEvent(phase: .drag, button: release.button, x: $0.x, y: $0.y, modifiers: release.modifiers))
        }
        return moves + [.mouse(MacMouseEvent(phase: .up, button: release.button, x: release.x + dx, y: release.y + dy,
                                             clickCount: release.clickCount, modifiers: release.modifiers))]
    }

    func verdict(landed frame: MacAXFrame?) -> MacActClosedLoop.ActClassification? {
        guard carried, let moved = travel(frame), moved.x != 0 || moved.y != 0,
              Self.along(moved.x, asked.x), Self.along(moved.y, asked.y), let to = frame else { return nil }
        func signed(_ value: Double) -> String {
            let whole = Int(value.rounded())
            return whole < 0 ? "\(whole)" : "+\(whole)"
        }
        let off = (x: (moved.x - asked.x).rounded(), y: (moved.y - asked.y).rounded())
        let went = "The window moved from (\(Int(window.frame.x)), \(Int(window.frame.y))) to (\(Int(to.x)), \(Int(to.y)))"
        let requested = "the requested \(signed(asked.x)), \(signed(asked.y))"
        let note = off.x == 0 && off.y == 0 ? "\(went), \(requested)."
            : "\(went), \(signed(moved.x)), \(signed(moved.y)) against \(requested); it is off by \(signed(off.x)), \(signed(off.y))."
        return .init(status: "acted", note: note)
    }

    private static func display(_ x: Double, _ y: Double) -> CGDirectDisplayID? {
        var display: CGDirectDisplayID = 0
        var count: UInt32 = 0
        guard CGGetDisplaysWithPoint(CGPoint(x: x, y: y), 1, &display, &count) == .success, count == 1 else { return nil }
        return display
    }
}

extension MacControl {
    func handCarry(_ plan: [MacHandStep], context: MacOperationContext) -> MacHandCarry? {
        let events = plan.compactMap { step -> MacMouseEvent? in
            if case .mouse(let event) = step { return event }
            return nil
        }
        guard let press = events.first(where: { $0.phase == .down }), let release = events.first(where: { $0.phase == .up }),
              let window = SystemMacVisualObstructionProbe.inputTop(in: SystemMacVisualObstructionProbe.windows(), x: press.x, y: press.y),
              let acts = accessibilityActSource(context: context) as? SystemMacAXActSource else { return nil }
        let titled = MacAXExecutionLane.sync { () -> Bool in
            guard let hit = acts.elementAtPosition(x: press.x, y: press.y, pid: window.ownerPID, context: context),
                  let element = acts.element(hit.handle) else { return false }
            let root: AXUIElement
            if hit.role == kAXWindowRole {
                root = element
            } else {
                guard ["AXToolbar", kAXStaticTextRole].contains(hit.role),
                      let owner = MacAXAttributeRead.copyElement(element, kAXWindowAttribute, context: context),
                      let parent = MacAXAttributeRead.parent(element, context: context),
                      MacAXNativeElementIdentity(element: parent) == MacAXNativeElementIdentity(element: owner) else { return false }
                root = owner
            }
            return MacAXWindowIdentity.rectsMatch(try? MacAXAttributeRead.checkedFrame(root, context: context), window.frame)
        }
        return titled ? MacHandCarry(window: window, press: press, release: release) : nil
    }

    func titleGrab(_ plan: [MacHandStep], context: MacOperationContext) -> [MacHandStep] {
        guard let press = plan.lazy.compactMap({ step -> MacMouseEvent? in
                  if case .mouse(let event) = step, event.phase == .down { return event }
                  return nil
              }).first,
              let window = SystemMacVisualObstructionProbe.inputTop(in: SystemMacVisualObstructionProbe.windows(), x: press.x, y: press.y),
              let acts = accessibilityActSource(context: context) as? SystemMacAXActSource else { return plan }
        let shift = MacAXExecutionLane.sync { () -> Double? in
            guard let hit = acts.elementAtPosition(x: press.x, y: press.y, pid: window.ownerPID, context: context),
                  hit.role == kAXStaticTextRole, let element = acts.element(hit.handle),
                  let owner = MacAXAttributeRead.copyElement(element, kAXWindowAttribute, context: context),
                  let parent = MacAXAttributeRead.parent(element, context: context),
                  MacAXNativeElementIdentity(element: parent) == MacAXNativeElementIdentity(element: owner) else { return nil }
            let ownerIdentity = MacAXNativeElementIdentity(element: owner)
            for step in 1...24 {
                for side in [-1.0, 1.0] {
                    let x = press.x + side * Double(step) * 16
                    guard x > window.frame.x + 8, x < window.frame.x + window.frame.w - 8,
                          let open = acts.elementAtPosition(x: x, y: press.y, pid: window.ownerPID, context: context),
                          open.role == kAXWindowRole, let bar = acts.element(open.handle),
                          MacAXNativeElementIdentity(element: bar) == ownerIdentity else { continue }
                    return x - press.x
                }
            }
            return nil
        }
        guard let shift else { return plan }
        return plan.map { step in
            guard case .mouse(let event) = step else { return step }
            return .mouse(MacMouseEvent(phase: event.phase, button: event.button, x: event.x + shift, y: event.y,
                                        clickCount: event.clickCount, modifiers: event.modifiers))
        }
    }

    func carriedRelease(_ carry: MacHandCarry?, _ step: MacHandStep) async -> [MacHandStep]? {
        guard let carry, carry.sample(before: step), carry.carried else { return nil }
        return carry.extending(landed: await settledFrame(carry))
    }

    func draggedRelease(_ pressedOver: Set<Int>?, _ step: MacHandStep) async -> [MacHandStep]? {
        guard let pressedOver, case .mouse(let release) = step, release.phase == .up else { return nil }
        let level = Int(CGWindowLevelForKey(.draggingWindow))
        func inFlight() -> Bool {
            SystemMacVisualObstructionProbe.windows().contains { $0.layer == level && !pressedOver.contains($0.number) }
        }
        guard !inFlight() else { return nil }
        for _ in 0..<36 {
            do { try await Task.sleep(for: .milliseconds(16)) } catch { return nil }
            if inFlight() {
                return [.mouse(MacMouseEvent(phase: .drag, button: release.button, x: release.x, y: release.y, modifiers: release.modifiers)), step]
            }
        }
        return nil
    }

    func carriedVerdict(_ carry: MacHandCarry?) async -> MacActClosedLoop.ActClassification? {
        guard let carry, carry.carried else { return nil }
        return carry.verdict(landed: await settledFrame(carry))
    }

    private func settledFrame(_ carry: MacHandCarry) async -> MacAXFrame? {
        var last = carry.frame()
        for _ in 0..<12 {
            do { try await Task.sleep(for: .milliseconds(16)) } catch { return nil }
            let read = carry.frame()
            if let read, read == last { return read }
            last = read
        }
        return nil
    }
}
