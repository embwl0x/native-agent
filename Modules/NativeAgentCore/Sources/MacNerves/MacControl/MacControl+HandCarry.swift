import Foundation
import CoreGraphics
import ApplicationServices
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MacControl+HandCarry.swift` | `MacHandCarry`: a drag pressed on a window's title area or edge moves or resizes that window by accessibility, after the same check as any press, since the window server takes no addressed drag there, and fails when the window did not move; a drag of anything else is let go once the app shows its drag in flight (a new window at the dragging level), read at frame pace for up to 36 frames, over the window it was meant for, uncovered there and on top, or is taken back to where it started and let go there; a drag that shows none is let go as it is |

struct MacHandCarry {
    let window: MacAXNativeElementIdentity
    let from: CGRect
    let asked: CGRect
    let press: MacMouseEvent
    let path: MacFourVerbs.PointerPath

    init?(pressed press: MacMouseEvent, on path: MacFourVerbs.PointerPath, released release: CGPoint, window: MacAXNativeElementIdentity, frame: CGRect, title: CGFloat?) {
        let reach: CGFloat = 3
        let (dx, dy) = (release.x - press.x, release.y - press.y)
        let left = press.x - frame.minX <= reach, right = frame.maxX - press.x <= reach
        let top = press.y - frame.minY <= reach, bottom = frame.maxY - press.y <= reach
        self.window = window
        self.press = press
        self.path = path
        from = frame
        if left || right || top || bottom {
            guard MacSeat.resizes(window) else { return nil }
            let width = frame.width + (left ? -dx : right ? dx : 0), height = frame.height + (top ? -dy : bottom ? dy : 0)
            guard width >= 1, height >= 1 else { return nil }
            asked = CGRect(x: frame.minX + (left ? dx : 0), y: frame.minY + (top ? dy : 0), width: width, height: height)
        } else if let title, press.y < title {
            asked = frame.offsetBy(dx: dx, dy: dy)
        } else { return nil }
    }

    func verdict(landed: CGRect?, error: AXError) -> (moved: Bool, answer: MacActClosedLoop.ActClassification) {
        func spoken(_ frame: CGRect) -> String {
            let place = "(\(Int(frame.minX)), \(Int(frame.minY)))"
            return asked.size == from.size ? place : "\(Int(frame.width))\u{00D7}\(Int(frame.height)) at \(place)"
        }
        let said = error == .success ? "" : " Accessibility answered with error \(error.rawValue)."
        guard let landed else { return (true, .init(status: "acted_unobserved", note: "The move was sent; where the window is now cannot be read." + said)) }
        guard landed != from else { return (false, .init(status: "acted_mismatch", note: "The window did not move from \(spoken(from))." + said)) }
        let went = "The window went from \(spoken(from)) to \(spoken(landed))"
        let exact = abs(landed.minX - asked.minX) <= 1 && abs(landed.minY - asked.minY) <= 1
            && abs(landed.width - asked.width) <= 1 && abs(landed.height - asked.height) <= 1
        return (true, .init(status: "acted", note: exact ? went + ", as asked." : went + "; the drag asked for \(spoken(asked))." + said))
    }
}

extension MacControl {
    func handCarry(_ plan: [MacHandStep], context: MacOperationContext) -> MacHandCarry? {
        let events = plan.compactMap { step -> MacMouseEvent? in
            if case .mouse(let event) = step { return event }
            return nil
        }
        guard let seat = context.seat, let press = events.first(where: { $0.phase == .down }), let release = events.first(where: { $0.phase == .up }),
              press.button == .left, press.modifiers.isEmpty,
              let path = context.pointerPath ?? inputPath(press, plan: [], target: nil, context: context),
              let bound = path.picture?.start ?? path.source.window?.nativeWindow.flatMap(MacSeat.number),
              let acts = accessibilityActSource(context: context) as? SystemMacAXActSource else { return nil }
        return MacAXExecutionLane.sync {
            guard let hit = acts.elementAtPosition(x: press.x, y: press.y, pid: seat.pid, context: context),
                  let element = acts.element(hit.handle) else { return nil }
            let root: AXUIElement
            if hit.role == kAXWindowRole {
                root = element
            } else {
                guard let owner = MacAXAttributeRead.copyElement(element, kAXWindowAttribute, context: context) else { return nil }
                root = owner
            }
            let window = MacAXNativeElementIdentity(element: root)
            guard MacSeat.number(window) == bound, let frame = (try? MacAXAttributeRead.checkedFrame(root, context: context))?.rect else { return nil }
            var title: CGFloat?
            if hit.role == kAXWindowRole {
                title = MacAXAttributeRead.copyElement(root, kAXCloseButtonAttribute, context: context)
                    .flatMap { try? MacAXAttributeRead.checkedFrame($0, context: context) }.map { 2 * $0.rect.midY - frame.minY }
            } else if ["AXToolbar", kAXStaticTextRole].contains(hit.role), let parent = MacAXAttributeRead.parent(element, context: context),
                      MacAXNativeElementIdentity(element: parent) == window {
                title = frame.maxY
            }
            return MacHandCarry(pressed: press, on: .init(source: path.source, start: path.start, destination: nil, end: nil, picture: path.picture),
                                released: CGPoint(x: release.x, y: release.y), window: window, frame: frame, title: title)
        }
    }

    func carried(_ carry: MacHandCarry, gesture: String, steps: Int, started: Date, turn: Turn, context: MacOperationContext) async -> MacControlResult {
        if let error = pointerRefusal(carry.path, event: carry.press, context: context) {
            return injectionRefusal(action: "hand", error: error, extra: ["effects": .string("none")])
        }
        guard let seat = context.seat, seat.admitsInput(context: context) else {
            return personYield(action: "hand", plan: [], at: 0, named: nil, posted: 0, context: context)
                ?? context.driver?.takeAppActRefusal()?.result(action: "hand")
                ?? injectionRefusal(action: "hand", error: "gesture_cancelled", extra: ["effects": .string("none")])
        }
        turn.macContinuation?.actionStarted()
        let placed = MacSeat.place(carry.window, at: carry.asked.origin)
        let sized = carry.asked.size == carry.from.size ? .success : MacSeat.size(carry.window, to: carry.asked.size)
        context.driver?.noteDelivered(to: seat.pid)
        seat.notePosted()
        let verdict = carry.verdict(landed: await settledFrame(carry), error: placed == .success ? sized : placed)
        return MacControlResult(ok: verdict.moved, action: "hand", output: .object([
            "gesture": .string(gesture), "steps": .int(Int64(steps)), "requested_events_emitted": .int(0),
            "guidance": verdict.moved ? .null : verdict.answer.note.map(JSONValue.string) ?? .null,
            "ax_delivered": .bool(true), "method": .string("AXPosition"), "hand_neutral": .bool(true),
        ].merging(verdict.answer.receipt) { _, new in new }), error: verdict.moved ? nil : "window_not_moved", durationMs: Int(now().timeIntervalSince(started) * 1000))
    }

    func draggedRelease(_ release: MacMouseEvent, pressedOver: Set<Int>, context: MacOperationContext) async -> (steps: [MacHandStep]?, refusal: MacControlResult?) {
        guard let path = context.pointerPath else { return (nil, nil) }
        let level = Int(CGWindowLevelForKey(.draggingWindow))
        func isDragImage(_ window: MacVisualWindowRecord) -> Bool { window.layer == level && !pressedOver.contains(window.number) }
        var waited = 0
        while !SystemMacVisualObstructionProbe.windows().contains(where: isDragImage) {
            guard waited < 36 else {
                guard let destination = path.destination?.window, destination.pid != path.source.window?.pid else { return (nil, nil) }
                return (nil, injectionRefusal(action: "hand", error: "no_drag_started", extra: ["guidance": .string(
                    "The app started no drag of what was pressed, so nothing could be dropped in the other app.")]))
            }
            waited += 1
            do { try await Task.sleep(for: .milliseconds(16)) } catch { return (nil, nil) }
        }
        func letGo(at point: CGPoint) -> [MacHandStep] {
            [.mouse(MacMouseEvent(phase: .drag, button: release.button, x: point.x, y: point.y, modifiers: release.modifiers)),
             .mouse(MacMouseEvent(phase: .up, button: release.button, x: point.x, y: point.y, clickCount: release.clickCount, modifiers: release.modifiers))]
        }
        var point = CGPoint(x: release.x, y: release.y), home = CGPoint(x: path.start.x, y: path.start.y)
        let aim = path.destination?.window
        let native: MacAXNativeElementIdentity? = if let picture = path.picture {
            if let end = picture.end, let aim { MacSeat.window(numbered: end, of: aim.pid, live: context.liveWindows) } else { nil }
        } else { aim?.nativeWindow }
        func undropped(_ code: String, _ why: String) -> MacControlResult {
            injectionRefusal(action: "hand", error: code, extra: ["guidance": .string(
                why + ", so the drag was taken back to where it started. The drop did not happen.")])
        }
        var refusal: MacControlResult? = undropped("drop_window_covered", "The window this was to be dropped in could not be shown at that point")
        if let aim, let native, let number = MacSeat.number(native) {
            let cleared: (shown: Bool, moved: MacSeat.Moved?) = if context.seat == nil { (true, nil) } else { MacSeat.uncover(native, at: point) }
            if let moved = cleared.moved {
                context.seat?.note(moved: moved)
                if let landed = moved.landed {
                    let (dx, dy) = (landed.x - moved.from.x, landed.y - moved.from.y)
                    point = CGPoint(x: point.x + dx, y: point.y + dy)
                    if native == path.source.window?.nativeWindow { home = CGPoint(x: home.x + dx, y: home.y + dy) }
                }
            }
            let windows = SystemMacVisualObstructionProbe.windows(own: true).filter { !isDragImage($0) }
            if cleared.shown, SystemMacVisualObstructionProbe.topmost(in: windows, x: point.x, y: point.y)?.number == number {
                let drop = MacMouseEvent(phase: .up, button: release.button, x: point.x, y: point.y)
                refusal = MacAppActGate.refusal(pid: aim.pid, looking: context.looking, context: context)?.result(action: "hand")
                    ?? pointerRefusal(path, event: drop, dropping: true, context: context).map { undropped($0, "What the drag was meant for is not at that point now (\($0))") }
            }
        }
        guard refusal == nil else { return (letGo(at: home), refusal) }
        return (letGo(at: point), nil)
    }

    private func settledFrame(_ carry: MacHandCarry) async -> CGRect? {
        var last = MacSeat.frame(of: carry.window)
        for _ in 0..<12 {
            do { try await Task.sleep(for: .milliseconds(16)) } catch { return last }
            let read = MacSeat.frame(of: carry.window)
            if let read, read == last, read != carry.from { return read }
            last = read
        }
        return last
    }
}
