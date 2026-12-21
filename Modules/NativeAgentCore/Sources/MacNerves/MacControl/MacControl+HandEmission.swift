import Foundation
import CoreGraphics
import ApplicationServices
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MacControl+HandEmission.swift` | Deliver hand events under driver and watched-window checks; say what went out when hands yield to the person; a click on the menu bar or a Dock item with no window in view goes without a watched window |

extension MacControl {
    func handInputCounts(context: MacOperationContext) -> (posted: Int, recovery: Int) {
        guard let driver = context.driver else { return (0, 0) }
        return (driver.inputCount - context.inputStartCounts.requested, driver.recoveryEventCount - context.inputStartCounts.recovery)
    }

    static let personActive = "user_active"

    static func handWords(_ sent: ArraySlice<MacHandStep>, of plan: [MacHandStep], named: String?) -> String? {
        let whole = sent.count == plan.count
        var characters = 0, keys = 0, clicks = 0, drags = 0, scrolls = 0, moved = false, dragging = false
        var held: MacMouseEvent?
        for step in sent {
            switch step {
            case .key(let event) where event.down: if event.unicodeText != nil { characters += 1 } else { keys += 1 }
            case .mouse(let event):
                switch event.phase {
                case .down: held = event
                case .drag: held = event; dragging = true
                case .up:
                    if held != nil { if dragging { drags += 1 } else { clicks += 1 } }
                    held = nil; dragging = false
                case .move: moved = true
                }
            case .scroll: scrolls += 1
            default: break
            }
        }
        if let named { return characters + keys + clicks + drags + scrolls == 0 && held == nil && !moved ? nil : whole ? named : "part of " + named }
        var parts: [String] = []
        if moved, held == nil, clicks + drags == 0 { parts.append("moved the pointer") }
        if let held { parts.append("the \(dragging ? "drag" : "press"), abandoned at (\(Int(held.x)), \(Int(held.y)))") }
        if clicks > 0 { parts.append(clicks == 1 ? "a click" : "\(clicks) clicks") }
        if drags > 0 { parts.append(drags == 1 ? "a drag" : "\(drags) drags") }
        if keys > 0 { parts.append(keys == 1 ? "a key press" : "\(keys) key presses") }
        let total = whole ? characters : plan.reduce(0) { $0 + ($1.keyEvent?.down == true && $1.keyEvent?.unicodeText != nil ? 1 : 0) }
        if total > 0 { parts.append(whole ? "typed \(total) characters" : "typed \(characters) of \(total) characters") }
        if scrolls > 0 { parts.append(scrolls == 1 ? "a scroll step" : "\(scrolls) scroll steps") }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    private static func pending(_ step: MacHandStep) -> String {
        switch step {
        case .mouse(let event) where event.phase == .down: " before the click"
        case .mouse(let event) where event.phase == .move: " before the next pointer move"
        case .key(let event) where event.down && event.unicodeText == nil: " before the next key press"
        case .scroll: " before the scroll"
        default: ""
        }
    }

    func personYield(action: String, plan: [MacHandStep], at index: Int, named: String?, posted: Int,
                     context: MacOperationContext) -> MacControlResult? {
        guard let driver = context.driver, let why = driver.personActive else { return nil }
        let earlier = context.actBegan.map { driver.gestures(since: $0) } ?? []
        var parts = earlier.compactMap { gesture in Self.handWords(gesture.plan[...], of: gesture.plan, named: gesture.named).map { $0 + " went out" } }
        if let current = Self.handWords(plan[..<index], of: plan, named: named) { parts.append(current) }
        let held = driver.holdsInputs
        driver.releaseHeldInputs()
        let stuck = driver.holdsInputs
        let sent = parts.isEmpty ? (posted > 0 ? "the pointer moved part of the way" : "nothing was sent") : parts.joined(separator: "; ")
        let release = stuck ? " Releasing a held key or button failed, so it may still be down."
            : held ? " The held keys and buttons were released." : ""
        let words = String(sent.prefix(1)).uppercased() + String(sent.dropFirst()) + ", then I yielded"
            + (index < plan.count ? Self.pending(plan[index]) : "") + "." + release
            + " " + why
        driver.notePersonYield(words: words)
        let effects = posted > 0 || !earlier.isEmpty
        return injectionRefusal(action: action, error: Self.personActive, status: 409, extra: [
            "status": .string("yielded_to_user"), "guidance": .string(words), "status_note": .string(words),
            "diagnostic": .string(words), "verified": .bool(false), "held_input_released": .bool(!stuck),
            "effects": .string(effects ? "unknown" : "none"), "effects_may_have_occurred": .bool(effects),
        ])
    }

    func executeHand(
        _ plan: [MacHandStep], action: String, body: [String: JSONValue] = [:], toPid: Int32? = nil, named: String? = nil,
        prepare: (MacHandStep) async -> MacControlResult? = { _ in nil },
        reshape: (MacHandStep) async -> [MacHandStep]? = { _ in nil },
        turn: Turn, context: MacOperationContext, target: MacAXActTarget? = nil,
        validate: (MacHandStep) -> MacControlResult? = { _ in nil }) async -> (emitted: Int, recovery: Int,
            refusal: MacControlResult?) {
        let start = handInputCounts(context: context).posted
        func result(_ refusal: MacControlResult?) -> (Int, Int, MacControlResult?) {
            let counts = handInputCounts(context: context)
            return (counts.posted - start, counts.recovery, refusal)
        }
        func stopped(_ refusal: MacControlResult) -> (Int, Int, MacControlResult?) {
            context.driver?.releaseHeldInputs()
            return result(refusal)
        }
        func cancelled() -> MacControlResult {
            injectionRefusal(action: action, error: action == "hand" ? "gesture_cancelled" : "cancelled", extra: [
                "status": .string(action == "hand" ? "interrupted" : "cancelled"),
                "verified": .bool(false),
                "guidance": .string("""
                    Cancellation stopped further input. Already emitted input was not undone; observe the current screen before any further action.
                    """),
            ])
        }
        let path: MacFourVerbs.PointerPath?
        if let bound = context.pointerPath {
            path = bound
        } else if let first = plan.lazy.compactMap({ step -> MacMouseEvent? in
            if case .mouse(let event) = step { return event }
            return nil
        }).first {
            guard let bound = inputPath(first, plan: plan, target: target, context: context) else {
                return stopped(injectionRefusal(action: action, error: "target_point_obstructed"))
            }
            path = bound
        } else { path = nil }
        let imageWindows = body["image_frame"]?.stringValue.map { MacImageFrames.frame($0, turn: turn, context: context)?.geometry.capture?.windowNumbers ?? [] }
        func checkPointer(_ step: MacHandStep, pressedOver: Set<Int>? = nil) -> MacControlResult? {
            if let refusal = validate(step) { return refusal }
            guard let path else { return injectionRefusal(action: action, error: "target_point_obstructed") }
            let event: MacMouseEvent
            if case .mouse(let mouse) = step { event = mouse }
            else {
                guard let point = AgentPointerHold.lastAgentPoint, point.x == path.start.x, point.y == path.start.y else {
                    return injectionRefusal(action: action, error: "target_point_obstructed")
                }
                event = MacMouseEvent(phase: .move, button: .left, x: point.x, y: point.y)
            }
            if let error = pointerRefusal(path, event: event, imageWindows: imageWindows, pressedOver: pressedOver, context: context) {
                return injectionRefusal(action: action, error: error)
            }
            let windows = [path.destination?.window, path.source.window].compactMap { $0 }
            if windows.isEmpty, path.source.target == nil, SystemMacVisualObstructionProbe.onSystemChrome(x: event.x, y: event.y) { return nil }
            guard let window = windows.first,
                  context.requiredFrontPid == nil || window.pid == context.requiredFrontPid,
                  let focused = MacAXWindowIdentity.Focus.read(pid: window.pid, context: context)?.window,
                  windows.contains(where: { $0.pid == window.pid && $0.nativeWindow == focused }) else {
                return injectionRefusal(action: action, error: "front_window_changed", extra: ["guidance": .string(
                    "front_window_changed: the window I looked at is no longer its app's focused window, or its identity could not be re-established"
                        + " (a new document can change identity as it settles). This step was not sent.")])
            }
            guard accessibilitySource(context: context).frontmostApp()?.processIdentifier == window.pid else {
                return injectionRefusal(action: action, error: "front_changed")
            }
            return nil
        }
        let keys = plan.contains { $0.keyEvent?.down == true }
        let pid = toPid ?? context.requiredFrontPid ?? context.sightedHandWindow?.pid
            ?? (keys ? accessibilitySource(context: context).frontmostApp()?.processIdentifier : nil)
        let focus = context.keyFocus ?? (keys ? MacFourVerbs.KeyFocus(
            expected: pid.flatMap { MacAXWindowIdentity.Focus.read(pid: $0, context: context) },
            window: context.sightedHandWindow) : nil)
        var emitting = plan
        let dwells = body["gesture"]?.stringValue == "hover"
        if dwells { AgentPointerHold.dwell(true) }
        defer { if dwells { AgentPointerHold.dwell(false) } }
        func yielded(at index: Int) -> MacControlResult? {
            personYield(action: action, plan: emitting, at: index, named: named,
                posted: handInputCounts(context: context).posted - start, context: context)
        }
        var index = -1
        var pressedOver: Set<Int>?
        while index + 1 < emitting.count {
            index += 1
            if let reshaped = await reshape(emitting[index]), !reshaped.isEmpty, !reshaped.contains(where: { step in
                guard case .mouse = step else { return false }
                return checkPointer(step, pressedOver: pressedOver) != nil
            }) {
                emitting.replaceSubrange(index...index, with: reshaped)
            }
            let step = emitting[index]
            if Task.isCancelled { return stopped(cancelled()) }
            if let refusal = await attentionActionRefusal(action: action, body: body, turn: turn, context: context) { return stopped(refusal) }
            if let refusal = await prepare(step) { return stopped(refusal) }
            if Task.isCancelled { return stopped(cancelled()) }
            var lateRefusal: MacControlResult?
            do {
                switch step {
                case .key(let event):
                    if toPid == nil, event.down { try await requirePersonKeyboardFree() }
                    if let refusal = validate(step) { return stopped(refusal) }
                    if event.down {
                        guard let pid, let focus, !eventSink.secureKeyboardEntryActive,
                              toPid != nil || accessibilitySource(context: context).frontmostApp()?.processIdentifier == pid,
                              focus.matches(pid: pid, editorAcquired: event.unicodeText != nil && body["gesture"] == .string("click_type"),
                                            context: context) else {
                            return stopped(injectionRefusal(action: action, error: "focus_moved"))
                        }
                    }
                    if Task.isCancelled { return stopped(cancelled()) }
                    let inputContext = context.with(\.looking, context.looking && MacAppActGate.holdingAllowsLooking(body))
                    let posted = if let toPid {
                        eventSink.post(key: event, toPid: toPid, turn: turn, context: inputContext)
                    } else {
                        (!event.down || inputContext.driver?.allowsEmission(context: inputContext) == true)
                            && eventSink.post(key: event, turn: turn, context: inputContext)
                    }
                    guard posted else {
                        if let yielded = yielded(at: index) { return stopped(yielded) }
                        if let refusal = context.driver?.takeAppActRefusal() { return stopped(refusal.result(action: action)) }
                        if Task.isCancelled { return stopped(cancelled()) }
                        return stopped(injectionRefusal(action: action, error: toPid == nil ? "key_not_posted" : "needs_front"))
                    }
                case .mouse(let event):
                    if event.phase == .down { pressedOver = Set(SystemMacVisualObstructionProbe.windows().map(\.number)) }
                    let pressed = pressedOver
                    try await eventSink.send(mouse: event, turn: turn, context: context) {
                        lateRefusal = checkPointer(step, pressedOver: pressed)
                        return lateRefusal == nil
                    }
                case .scroll(let event):
                    try await eventSink.send(scroll: event, turn: turn, context: context) {
                        lateRefusal = checkPointer(step)
                        return lateRefusal == nil
                    }
                case .wait(let duration):
                    guard duration > .zero else { continue }
                    let binding = context.driver
                    let store = attentionStore
                    do {
                        try await withThrowingTaskGroup(of: Void.self) { group in
                            group.addTask { try await Task.sleep(for: duration) }
                            group.addTask {
                                for await _ in await store.driverChanges() {
                                    if binding?.allowsAction(context: context) != true { return }
                                }
                            }
                            _ = try await group.next()
                            group.cancelAll()
                        }
                    } catch { return stopped(cancelled()) }
                    if let refusal = await attentionActionRefusal(action: action, body: body, turn: turn, context: context) { return stopped(refusal) }
                }
            } catch is CancellationError {
                return stopped(cancelled())
            } catch {
                if let yielded = yielded(at: index) { return stopped(yielded) }
                if let lateRefusal { return stopped(lateRefusal) }
                let posted = handInputCounts(context: context).posted > start
                return stopped(injectionRefusal(action: action, error: "window_motor_unconfirmed", extra: [
                    "message": .string(error.localizedDescription), "effects": .string(posted ? "unknown" : "none")]))
            }
            if let refusal = context.driver?.takeAppActRefusal() { return stopped(refusal.result(action: action)) }
        }
        if Task.isCancelled { return stopped(cancelled()) }
        if handInputCounts(context: context).posted > start { context.driver?.noteGesture(emitting, named: named) }
        return result(nil)
    }

    private func inputPath(_ first: MacMouseEvent, plan: [MacHandStep], target: MacAXActTarget?,
                           context: MacOperationContext) -> MacFourVerbs.PointerPath? {
        guard let pid = context.requiredFrontPid ?? accessibilitySource(context: context).frontmostApp()?.processIdentifier,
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

    struct WatchedWindowObstruction {
        enum Code: String {
            case covered
            case frontChanged = "front_changed"
        }

        let code: Code
        let detail: String
    }

    func watchedWindowMiss(_ step: MacHandStep, window number: Int, pid: Int32, context: MacOperationContext) -> WatchedWindowObstruction? {
        let windows = SystemMacVisualObstructionProbe.windows()
        switch step {
        case .mouse(let event):
            let hit = SystemMacVisualObstructionProbe.inputTop(in: windows, x: event.x, y: event.y)
            guard hit?.number != number else { return nil }
            let coveringWindow = hit.map { "\($0.ownerName)'s window \($0.number)" }
            return .init(code: .covered, detail: coveringWindow.map { "\($0) is at that point." } ?? "No window is at that point.")
        case .key(let event) where event.down:
            let focused = accessibilityActSource(context: context).focusedWindow(pid: pid, context: context)?.identity.frame
            let matches = focused.map { focused in windows.filter { window in
                window.ownerPID == pid && window.layer == 0
                    && abs(focused.x - window.frame.x) <= 2 && abs(focused.y - window.frame.y) <= 2
                    && abs(focused.w - window.frame.w) <= 2 && abs(focused.h - window.frame.h) <= 2
            } } ?? []
            guard matches.count == 1, matches[0].number == number else {
                return .init(code: .frontChanged, detail: "The watched window does not have keyboard focus.")
            }
            return nil
        case .key, .scroll, .wait: return nil
        }
    }
}
