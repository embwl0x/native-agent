import Darwin
import Foundation
import CoreGraphics
import ApplicationServices
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MacControl+HandGestures.swift` | Plan, admit, emit and adjudicate a requested hand gesture; a gesture in flight belongs to its press: the press is judged before it goes, moves while held and a plain release are not judged again, and a drop's release is judged with what the press raised (its menu, its drag image) set aside; a hit test that stops at the view holding the target, as in a panel another process draws, lands on the target; a double-click waits for the window or app it opens to come forward; an image point on the app's own pop-up over the window is what the image showed; a drag's release over the window it moved or resized is the drag's own; a click in the app's pop-up waits for the pop-up to close before the after-look; a triple-click is three clicks at one point, judged by the text it selects once the selection has the gesture's own shape (a word, a whole paragraph); a key's effect may be its window's title changing, as a page loads, and a key, with a focused window or only a focused element (a menu-bar panel), is answered by its first change: its window's effects, another app or window come forward, or, observed but not verified as the effect asked for (verification not required), the focus, the focused element's value or its selection moving; a scroll's wheel is judged at its point against the image like a click; a plain click on the menu bar or a Dock item is not judged against the window in front, and reads back what it brought (an app in front, a window back on screen, a menu or panel); letters typed while the app's menu is open go to the menu as type-ahead, with no text field asked for |

extension MacControl {
    func handleHand(_ body: [String: JSONValue], turn: Turn, context: MacOperationContext) async -> MacControlResult {
        let requiredFront = context.requiredFrontPid ?? body["require_front_pid"]?.integerValue.map { Int32(clamping: $0) }
        let context = context.with(\.requiredFrontPid, requiredFront)
        let started = now()
        if let refusal = injectionPreconditions(action: "hand", requiresSink: true, context: context) { return refusal }
        if let refusal = await attentionActionRefusal(action: "hand", body: body, turn: turn, context: context) { return refusal }
        guard let gesture = body["gesture"]?.stringValue?.lowercased(), !gesture.isEmpty else {
            return injectionRefusal(action: "hand", error: "missing required field: gesture", status: 400)
        }
        let button: MacMouseButton
        if body["button"] != nil {
            guard let raw = body["button"]?.stringValue?.lowercased(),
                  let parsed = MacMouseButton(rawValue: raw),
                  ["click", "double_click", "triple_click", "hold", "drag"].contains(gesture) else {
                return injectionRefusal(action: "hand", error: "invalid mouse button for gesture", status: 400)
            }
            button = parsed
        } else {
            button = .left
        }

        let waitMs: Int
        let suppliedTravelMs: Int?
        do {
            waitMs = try Self.handDurationMilliseconds(body["seconds"], field: "seconds", defaultMilliseconds: 600, range: 0...10)
            suppliedTravelMs = body["travel_seconds"] == nil ? nil : try Self.handDurationMilliseconds(
                body["travel_seconds"], field: "travel_seconds", defaultMilliseconds: 240, range: 0.08...2)
        } catch { return injectionRefusal(action: "hand", error: error.localizedDescription, status: 400) }
        var dragTravelMs: Int?
        var plan: [MacHandStep] = []
        var chords: [MacKeyChord] = []
        if let refusal = handGesturePlan(gesture: gesture, button: button, body: body, waitMs: waitMs,
            suppliedTravelMs: suppliedTravelMs, plan: &plan, chords: &chords, dragTravelMs: &dragTravelMs, context: context) {
            return refusal
        }

        guard !plan.isEmpty, MacHandRepertoire.isBalanced(plan) || ["key_down", "key_up"].contains(gesture) else {
            return injectionRefusal(action: "hand", error: "gesture plan was empty or unbalanced", status: 400)
        }
        if plan.contains(where: { $0.keyEvent != nil }),
           let refusal = MacActClosedLoop.secureInputRefusal(active: eventSink.secureKeyboardEntryActive) {
            return injectionRefusal(
                action: "hand",
                error: refusal.reason,
                extra: ["note": .string(refusal.note), "key_events": .int(0)]
            )
        }

        if gesture == "drag" { plan = titleGrab(plan, context: context) }
        let state = HandGestureState(started: started, gesture: gesture, plan: plan)
        let pid = context.sightedHandWindow?.pid ?? handTargetPID(plan, context: context)
        let held = await MacBodyNerve.holding(context.sightedHandWindow, pid: pid, turn: turn, context: context, expect: .hidInput) {
            let done = await performHandGesture(state, dragTravelMs: dragTravelMs, body: body, turn: turn, context: context)
            guard done.ok, state.emittedEvents > 0, !context.looking, let sent = context.sentInput else { return done }
            let holding = body["holding"]?.stringValue
            if !chords.isEmpty {
                sent.record("key", at: chords.map(\.source).joined(separator: " "), holding: holding)
            } else if gesture == "type" {
                sent.record(gesture, at: "the focused field", text: body["text"]?.stringValue, label: state.textFocus?.title, holding: holding)
            } else if ["click", "double_click", "triple_click", "click_type"].contains(gesture) {
                for case .mouse(let event) in plan where event.phase == .down {
                    let click = event.button == .left ? gesture : gesture == "double_click" ? "double_right_click" : "right_click"
                    sent.record(click, at: "screen point (\(event.x), \(event.y))", text: body["text"]?.stringValue,
                                label: state.textFocus?.title, holding: holding)
                    break
                }
            }
            return done
        }
        return held.value.recording(held.receipt)
    }

    func handTargetPID(_ plan: [MacHandStep], context: MacOperationContext) -> pid_t? {
        for case .mouse(let event) in plan where event.phase == .down {
            return MacAppActGate.pointPID(x: event.x, y: event.y)
        }
        return context.requiredFrontPid ?? accessibilitySource(context: context).frontmostApp()?.processIdentifier
    }

    private func performHandGesture(_ state: HandGestureState, dragTravelMs: Int?, body: [String: JSONValue],
                                    turn: Turn, context: MacOperationContext) async -> MacControlResult {
        let gesture = state.gesture
        let admission: HandGestureAdmission
        switch await handGestureAdmission(state, body: body, turn: turn, context: context) {
        case .refused(let refusal): return refusal
        case .admitted(let admitted): admission = admitted
        }
        if ["click", "double_click", "triple_click"].contains(gesture) { context.sentInput?.clickSurface = admission.surfaceWindowBefore }
        let inputSignals = ["type", "click_type", "key", "double_click", "triple_click"].contains(gesture) || admission.selectsAll
            || admission.pressedPopup != nil || admission.chrome != nil
            || gesture == "click" && admission.surfaceWindowBefore?.holdsTitleButton(x: body["x"]?.doubleValue, y: body["y"]?.doubleValue) == true
            ? MacWaitSignals(effects: effectObserverSource, activation: defaultMacAppActivationObserverSource(),
                pid: admission.requiredFront ?? accessibilitySource(context: context).frontmostApp()?.processIdentifier) : nil
        defer { inputSignals?.stop() }
        let dragSelectionBefore: (target: MacAXActTarget, selection: NSRange)? = ["drag", "double_click", "triple_click"].contains(gesture)
            ? (admission.requiredFront ?? accessibilitySource(context: context).frontmostApp()?.processIdentifier).flatMap { pid in
                accessibilityActSource(context: context).focusedElement(pid: pid, context: context).flatMap { target in
                    accessibilityActSource(context: context).textInput(target, context: context).map { (target, $0.selection) }
                }
            } : nil
        if let refusal = await handGestureEmission(state, admission, body: body, inputSignals: inputSignals, turn: turn,
            context: context) {
            return refusal
        }
        return await handGestureVerdict(state, admission, body: body, dragTravelMs: dragTravelMs, inputSignals: inputSignals,
            dragSelectionBefore: dragSelectionBefore, turn: turn, context: context)
    }

    private func handGesturePlan(
        gesture: String, button: MacMouseButton, body: [String: JSONValue], waitMs: Int, suppliedTravelMs: Int?,
        plan: inout [MacHandStep], chords: inout [MacKeyChord], dragTravelMs: inout Int?, context: MacOperationContext
    ) -> MacControlResult? {
        func point(_ xKey: String = "x", _ yKey: String = "y") -> CGPoint? {
            guard let x = body[xKey]?.numberValue(coercingStrings: false, finiteOnly: true), let y = body[yKey]?.numberValue(coercingStrings: false,
                finiteOnly: true),
                  x.isFinite, y.isFinite, abs(x) <= 100_000, abs(y) <= 100_000 else { return nil }
            return CGPoint(x: x, y: y)
        }
        do {
            switch gesture {
            case "click", "double_click", "triple_click", "click_type":
                guard let at = point() else {
                    return injectionRefusal(action: "hand", error: "gesture needs finite x/y", status: 400)
                }
                let count = gesture == "triple_click" ? 3 : gesture == "double_click" ? 2 : 1
                var steps = MacHandRepertoire.click(button: button, at: at, count: count)
                if gesture == "click_type" {
                    guard let text = body["text"]?.stringValue, !text.isEmpty else {
                        return injectionRefusal(action: "hand", error: "click_type needs text", status: 400)
                    }
                    _ = try MacKeySyntax.validateText(text)
                    steps += MacHandRepertoire.type(text: text)
                }
                plan = steps
            case "type":
                guard let text = body["text"]?.stringValue, !text.isEmpty else {
                    return injectionRefusal(action: "hand", error: "type needs text", status: 400)
                }
                _ = try MacKeySyntax.validateText(text)
                plan = MacHandRepertoire.type(text: text)
            case "hover":
                guard let at = point() else {
                    return injectionRefusal(action: "hand", error: "hover needs finite x/y", status: 400)
                }
                plan = MacHandRepertoire.hover(at: at, dwellMs: waitMs)
            case "move":
                guard let at = point() else {
                    return injectionRefusal(action: "hand", error: "move needs finite x/y", status: 400)
                }
                plan = MacHandRepertoire.move(to: at)
            case "hold":
                guard let at = point() else {
                    return injectionRefusal(action: "hand", error: "hold needs finite x/y", status: 400)
                }
                plan = MacHandRepertoire.pressAndHold(button: button, at: at, holdMs: waitMs)
            case "drag":
                guard let start = point(), let end = point("to_x", "to_y") else {
                    return injectionRefusal(action: "hand", error: "drag needs finite x/y and to_x/to_y", status: 400)
                }
                if body["travel_seconds"] != nil {
                    dragTravelMs = suppliedTravelMs
                }
                plan = try MacHandRepertoire.drag(
                    button: button,
                    from: start,
                    to: end,
                    steps: dragTravelMs.map { max(4, min(60, $0 / 16)) } ?? 18,
                    holdMs: dragTravelMs == nil ? min(waitMs, 1_500) : 0,
                    travelMs: dragTravelMs ?? MacHandRepertoire.reachMilliseconds(from: start, to: end)
                )
            case "scroll":
                guard let at = point() else {
                    return injectionRefusal(action: "hand", error: "scroll needs finite x/y", status: 400)
                }
                let dy = max(-120, min(body["dy"]?.integerValue.flatMap(Int.init(exactly:)) ?? -6, 120))
                let dx = max(-120, min(body["dx"]?.integerValue.flatMap(Int.init(exactly:)) ?? 0, 120))
                plan = MacHandRepertoire.move(to: at)
                    + MacHandRepertoire.scroll(dx: Int32(dx), dy: Int32(dy), unit: .line)
            case "key":
                guard let keys = body["keys"]?.stringValue else {
                    return injectionRefusal(action: "hand", error: "key needs keys", status: 400)
                }
                chords = try MacKeySyntax.parseChords(keys)
                plan = chords.flatMap(MacHandRepertoire.chord)
            case "hold_key", "key_down", "key_up":
                guard let keys = body["keys"]?.stringValue else {
                    return injectionRefusal(action: "hand", error: "\(gesture) needs a held key set", status: 400)
                }
                let held = try MacKeySyntax.parseHeldKeys(keys)
                plan = MacHandRepertoire.hold(
                    modifiers: held.modifiers,
                    keys: held.keys,
                    whileDoing: gesture == "hold_key" ? [.wait(.milliseconds(waitMs))] : []
                )
                if gesture != "hold_key" {
                    guard context.holdsAcrossCalls else {
                        return injectionRefusal(action: "hand", error: "\(gesture) holds a key across calls only inside a watch", status: 400)
                    }
                    plan = plan.filter { $0.keyEvent?.down == (gesture == "key_down") }
                }
            default:
                return injectionRefusal(
                    action: "hand",
                    error: "unknown gesture: \(gesture)",
                    status: 400
                )
            }

            if let rawHolding = body["holding"]?.stringValue?
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !rawHolding.isEmpty {
                guard gesture != "hold_key" else {
                    return injectionRefusal(
                        action: "hand",
                        error: "holding cannot wrap another keyboard hold gesture",
                        status: 400
                    )
                }
                let held = try MacKeySyntax.parseHeldKeys(rawHolding)
                plan = MacHandRepertoire.hold(modifiers: held.modifiers, keys: held.keys, whileDoing: plan)
            }
        } catch {
            return injectionRefusal(action: "hand", error: "invalid gesture: \(error)", status: 400)
        }
        return nil
    }

    private enum HandGestureAdmissionStep {
        case refused(MacControlResult)
        case admitted(HandGestureAdmission)
    }

    private struct HandGestureAdmission {
        let defersVisualVerification: Bool
        let beforeView: [String: JSONValue]?
        let requiredFront: Int32?
        let surfacePid: Int32?
        let surfaceWindowBefore: MacWindowSurface?
        let requiredWindow: Int?
        let requiredIdentity: MacAXWindowIdentity?
        let selectsAll: Bool
        let selectionTarget: MacAXActTarget?
        let wheel: (bar: MacDocumentScrollRestoration, delta: Int32)?
        let pressedPopup: Int?
        let chrome: MacChromeAnswer?
        let focus: MacFocusAnswer?
    }

    private func handGestureAdmission(
        _ state: HandGestureState, body: [String: JSONValue], turn: Turn, context: MacOperationContext
    ) async -> HandGestureAdmissionStep {
        let (gesture, plan) = (state.gesture, state.plan)
        let defersVisualVerification = body["defer_visual_verification"] == .bool(true)
        let beforeView = defersVisualVerification ? nil : visibleEvidence(await handleView([
            "max_marks": .int(60),
            "max_text_items": .int(80),
        ], context: context))

        let requiredFront = context.requiredFrontPid
        let surfacePid = ["click", "double_click", "triple_click", "hold", "drag", "key"].contains(gesture)
            ? handTargetPID(plan, context: context) : nil
        let requiredWindow = body["require_front_window"]?.integerValue.flatMap(Int.init(exactly:))
        let requiredIdentity: MacAXWindowIdentity?
        if let frameID = body["require_frame_id"]?.stringValue {
            guard let identity = await lookFrameStore.frame(frameId: frameID, context: context)?.windowIdentity,
                  identity.pid == requiredFront else {
                return .refused(injectionRefusal(action: "hand", error: "stale_frame",
                    extra: ["requested_events_emitted": .int(0)]))
            }
            requiredIdentity = identity
        } else { requiredIdentity = nil }
        let source = accessibilityActSource(context: context)
        func windowAtInput(_ pid: Int32) -> MacAXWindowIdentity? {
            if gesture == "key" { return source.focusedWindow(pid: pid, context: context)?.identity }
            guard let acts = source as? SystemMacAXActSource, let x = body["x"]?.numberValue(coercingStrings: false, finiteOnly: true),
                  let y = body["y"]?.numberValue(coercingStrings: false, finiteOnly: true),
                  let hit = acts.elementAtPosition(x: x, y: y, pid: pid, context: context), let element = acts.element(hit.handle) else { return nil }
            guard let root = [kAXWindowRole, kAXSheetRole].contains(hit.role) ? element
                : MacAXAttributeRead.copyElement(element, kAXWindowAttribute, context: context) else { return nil }
            let role = MacAXAttributeRead.copyString(root, kAXRoleAttribute, context: context) ?? ""
            let subrole = MacAXAttributeRead.copyString(root, kAXSubroleAttribute, context: context)
            return MacAXWindowIdentity(pid: pid, index: nil, role: role, subrole: subrole).retaining(root)
        }
        let hitWindow = if context.keyBurst != nil { context.keyBurst?.before?.window }
            else { surfacePid.flatMap { pid in MacAXExecutionLane.sync { windowAtInput(pid) } } }
        let expected = context.sightedHandWindow ?? requiredIdentity
        if gesture != "key", context.pointerPath == nil, body["image_frame"] == nil,
           let native = expected?.nativeWindow, let hit = hitWindow?.nativeWindow, hit != native {
            return .refused(injectionRefusal(action: "hand", error: "front_window_changed", extra: [
                "requested_events_emitted": .int(0),
                "guidance": .string("front_window_changed: a different window of the same app is under that point now, not the window I looked at. Nothing was sent.")]))
        }
        let surfaceWindowBefore = expected == nil || expected?.nativeWindow == hitWindow?.nativeWindow ? MacWindowSurface(hitWindow, context: context) : nil
        let chords = gesture == "key" ? body["keys"]?.stringValue.flatMap { try? MacKeySyntax.parseChords($0) } : nil
        if let chords, body["holding"] == nil {
            context.keyBurst?.captureInsertion(chords: chords, source: source, context: context)
        }
        let selectsAll = chords?.count == 1 && chords?.first?.keyCode == 0x00 && chords?.first?.modifiers == .command
        let selectionTarget = selectsAll ? accessibilitySource(context: context).frontmostApp().flatMap {
            accessibilityActSource(context: context).focusedElement(pid: $0.processIdentifier, context: context)
        } : nil
        if let requiredFront, let requiredWindow, let missed = plan.lazy.compactMap({ step -> WatchedWindowObstruction? in
            guard case .mouse = step else { return nil }
            return self.watchedWindowMiss(step, window: requiredWindow, pid: requiredFront, context: context)
        }).first {
            return .refused(injectionRefusal(action: "hand", error: missed.code.rawValue,
                extra: ["requested_events_emitted": .int(0), "detail": .string(missed.detail)]))
        }
        let imageCapture: MacImageCapture?
        if let imageID = body["image_frame"]?.stringValue {
            guard let capture = MacImageFrames.frame(imageID, turn: turn, context: context)?.geometry.capture else {
                return .refused(injectionRefusal(action: "hand", error: MacLookFrameStore.ResolveFailure.staleFrame.rawValue,
                    extra: ["requested_events_emitted": .int(0),
                            "guidance": .string("That image has no capture identity. Look again with pixels:true before pointing.")]))
            }
            imageCapture = capture
        } else { imageCapture = nil }
        state.imageCapture = imageCapture
        if gesture == "drag" { state.carry = handCarry(plan, context: context) }
        for step in plan {
            if let refusal = imageMiss(state, step, context: context) { return .refused(refusal) }
        }
        var wheel: (MacDocumentScrollRestoration, Int32)?
        if gesture == "scroll", let pid = requiredFront, case .mouse(let point)? = plan.first,
           plan.count == 2, case .scroll(let event) = plan[1],
           event.modifiers.isEmpty, (event.deltaX == 0) != (event.deltaY == 0),
           let source = accessibilitySource(context: context) as? SystemMacAXElementSource,
           let acts = accessibilityActSource(context: context) as? SystemMacAXActSource {
            let bar = MacAXExecutionLane.sync {
                guard let hit = acts.elementAtPosition(x: point.x, y: point.y, pid: pid, context: context),
                      let element = acts.element(hit.handle) else { return nil as MacDocumentScrollRestoration? }
                return MacDocumentScrollRestoration.capture(source: source, element: element,
                    horizontal: event.deltaX != 0, needsRestore: false, context: context)
            }
            if let bar { wheel = (bar, event.deltaX == 0 ? event.deltaY : event.deltaX) }
        }
        let pressedPopup: Int? = if gesture == "click", let pid = surfacePid ?? requiredFront,
            let x = body["x"]?.numberValue(coercingStrings: false, finiteOnly: true),
            let y = body["y"]?.numberValue(coercingStrings: false, finiteOnly: true),
            let top = SystemMacVisualObstructionProbe.inputTop(in: SystemMacVisualObstructionProbe.windows(), x: x, y: y),
            top.ownerPID == pid, top.layer > 0 || (imageCapture.map { $0.windows.count > 1 && $0.windowNumbers.contains(top.number)
                && $0.windows.last?.number != top.number } ?? false) { top.number } else { nil }
        let chrome: MacChromeAnswer? = if ["click", "double_click"].contains(gesture),
            let x = body["x"]?.numberValue(coercingStrings: false, finiteOnly: true),
            let y = body["y"]?.numberValue(coercingStrings: false, finiteOnly: true),
            SystemMacVisualObstructionProbe.onSystemChrome(x: x, y: y) { MacChromeAnswer.read() } else { nil }
        return .admitted(HandGestureAdmission(
            defersVisualVerification: defersVisualVerification, beforeView: beforeView,
            requiredFront: requiredFront, surfacePid: surfacePid, surfaceWindowBefore: surfaceWindowBefore,
            requiredWindow: requiredWindow, requiredIdentity: requiredIdentity, selectsAll: selectsAll,
            selectionTarget: selectionTarget, wheel: wheel, pressedPopup: pressedPopup, chrome: chrome,
            focus: gesture == "key" ? surfacePid.flatMap { MacFocusAnswer.read(pid: $0, context: context) } : nil))
    }

    private func handGestureEmission(
        _ state: HandGestureState, _ admission: HandGestureAdmission, body: [String: JSONValue], inputSignals: MacWaitSignals?,
        turn: Turn, context: MacOperationContext
    ) async -> MacControlResult? {
        let (gesture, plan) = (state.gesture, state.plan)
        let (requiredFront, requiredWindow, requiredIdentity) = (
            admission.requiredFront, admission.requiredWindow, admission.requiredIdentity)
        let execution = await executeHand(plan, action: "hand", body: body, prepare: { step in
            if Task.isCancelled { return injectionRefusal(action: "hand", error: "gesture_cancelled") }
            switch step {
            case .key(let event):
                if event.unicodeText != nil, !state.checkedTextInput, !state.typeAhead {
                    guard let inputSignals else { return injectionRefusal(action: "hand", error: "text_observer_unavailable") }
                    guard let pid = requiredFront ?? accessibilitySource(context: context).frontmostApp()?.processIdentifier else {
                        return injectionRefusal(action: "hand", error: "front_unknown")
                    }
                    if gesture != "click_type", MacFourVerbs.menuOpen(pid: pid) {
                        state.typeAhead = true
                        return nil
                    }
                    state.checkedTextInput = true
                    if gesture == "click_type", state.clickTarget?.pid != pid {
                        return injectionRefusal(action: "hand", error: "front_changed")
                    }
                    let editorBefore = gesture == "click_type" ? state.clickTarget?.element : nil
                    state.textFocus = await waitForTextFocus(
                        pid: pid, target: editorBefore, clickPoint: state.clickTarget?.point, signals: inputSignals
                    , context: context)
                    guard let textFocus = state.textFocus else {
                        return injectionRefusal(action: "hand", error: "text_editor_not_ready", extra: [
                            "requested_events_emitted": .int(Int64(state.emittedEvents)),
                            "text_events_emitted": .int(0),
                            "guidance": .string("The editor has not acquired text focus yet. No text was typed; inspect the app before continuing."),
                        ])
                    }
                    state.textInput = accessibilityActSource(context: context).textInput(textFocus, context: context)
                    if Task.isCancelled { return injectionRefusal(action: "hand", error: "gesture_cancelled") }
                    if let refusal = await attentionActionRefusal(action: "hand", body: body, turn: turn, context: context) {
                        return refusal
                    }
                    guard accessibilitySource(context: context).frontmostApp()?.processIdentifier == pid else {
                        return injectionRefusal(action: "hand", error: "front_changed")
                    }
                }
            case .mouse(let event):
                if gesture == "click_type", event.phase == .down {
                    guard let pid = requiredFront ?? accessibilitySource(context: context).frontmostApp()?.processIdentifier else {
                        return injectionRefusal(action: "hand", error: "front_unknown")
                    }
                    let target = accessibilityActSource(context: context).elementAtPosition(x: event.x, y: event.y, pid: pid, context: context)
                    state.clickTarget = (pid, target, CGPoint(x: event.x, y: event.y))
                }
            default: break
            }
            return nil
        }, reshape: { step in
            if let carried = await carriedRelease(state.carry, step) { return carried }
            return state.carry == nil && state.gesture == "drag" ? await draggedRelease(state.pressedOver, step) : nil
        }, turn: turn, context: context) { step in
            if let requiredIdentity {
                guard let focused = accessibilityActSource(context: context).focusedWindow(pid: requiredIdentity.pid, context: context),
                      case .matched = MacAXWindowIdentity.match(requiredIdentity, among: [(focused, focused.identity)]) else {
                    return injectionRefusal(action: "hand", error: "front_window_changed", extra: [
                        "requested_events_emitted": .int(Int64(state.emittedEvents)),
                        "effects_may_have_occurred": .bool(state.emittedEvents > 0),
                        "guidance": .string("front_window_changed: the app's focused window is no longer the window I looked at"
                            + (state.emittedEvents > 0 ? "; \(state.emittedEvents) of this act's inputs had already gone out, the rest were not sent."
                                : ". Nothing was sent."))])
                }
            }
            if let requiredFront, let requiredWindow,
               let missed = watchedWindowMiss(step, window: requiredWindow, pid: requiredFront, context: context) {
                return injectionRefusal(action: "hand", error: missed.code.rawValue, extra: [
                    "detail": .string(missed.detail),
                    "requested_events_emitted": .int(Int64(state.emittedEvents)),
                    "effects_may_have_occurred": .bool(state.emittedEvents > 0),
                ])
            }
            if case .key(let event) = step {
                if event.down, let refusal = MacActClosedLoop.secureInputRefusal(active: eventSink.secureKeyboardEntryActive) {
                    return injectionRefusal(action: "hand", error: refusal.reason, extra: ["note": .string(refusal.note)])
                }
                if let input = state.textFocus, event.down,
                   let pid = requiredFront ?? accessibilitySource(context: context).frontmostApp()?.processIdentifier,
                   accessibilityActSource(context: context).focusedElement(pid: pid, context: context)?.handle != input.handle
                    || !accessibilityActSource(context: context).acceptsTextInput(input, context: context) {
                    return injectionRefusal(action: "hand", error: "focus_moved")
                }
            }
            if let refusal = imageMiss(state, step, context: context) { return refusal }
            if case .mouse(let event) = step, event.phase == .down {
                state.pressedOver = Set(SystemMacVisualObstructionProbe.windows().map(\.number))
            }
            if let requiredFront, accessibilitySource(context: context).frontmostApp()?.processIdentifier != requiredFront {
                return injectionRefusal(action: "hand", error: "front_changed")
            }
            return nil
        }
        if let refusal = handback(state, execution) { return refusal }
        return nil
    }

    func pointerRefusal(_ path: MacFourVerbs.PointerPath, event: MacMouseEvent, imageWindows: Set<Int>? = nil, pressedOver: Set<Int>? = nil,
                        context: MacOperationContext) -> String? {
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
                do { return try MacAXWindowIdentity.readDocument(native.element, context: context) == window.document } catch { return false }
            }
            func check(_ aim: MacFourVerbs.PointerAim, at point: MacPointerPosition, crossing: Bool = false, moving: Bool = false) -> String? {
                if aim.target == nil, !dragging, !crossing, SystemMacVisualObstructionProbe.onSystemChrome(x: point.x, y: point.y) { return nil }
                guard let window = aim.window, let native = window.nativeWindow,
                      window.isCurrent(context: context) || moving && carried(window),
                      crossing || !aim.requiresTarget || aim.target != nil else { return changed }
                let pressing = Set(aims.compactMap { $0.window?.pid })
                let dragLevel = Int(CGWindowLevelForKey(.draggingWindow))
                let screen = SystemMacVisualObstructionProbe.windows().filter { record in
                    pressedOver.map { $0.contains(record.number) || !pressing.contains(record.ownerPID) && record.layer != dragLevel } ?? true
                }
                let top = SystemMacVisualObstructionProbe.inputTop(in: screen, x: point.x, y: point.y)
                guard top?.ownerPID == window.pid else { return covered }
                let imageBound = imageWindows != nil
                if aim.target == nil, !crossing, let top, imageWindows?.contains(top.number) == true,
                   !MacAXWindowIdentity.rectsMatch(top.frame, window.frame) { return nil }
                guard let acts,
                      let hit = acts.elementAtPosition(x: point.x, y: point.y, pid: window.pid, context: context),
                      var element = acts.element(hit.handle) else {
                    return !crossing && imageBound && aim.target == nil && MacAXWindowIdentity.rectsMatch(top?.frame, window.frame) ? nil : covered
                }
                var hasTarget = crossing || aim.target == nil
                func answers(_ element: AXUIElement, _ target: MacFourVerbs.NativeTarget) -> Bool {
                    let role = MacAXAttributeRead.copyString(element, kAXRoleAttribute, context: context)
                    let label = role.map { MacAXAttributeRead.copyLabel(element, role: $0, context: context) }
                    return role == target.role && (try? MacAXAttributeRead.checkedFrame(element, context: context)) == target.frame
                        && label?.identity == target.label
                        && (context.looking || (try? MacAXAttributeRead.checkedEnabled(element, context: context)) != false)
                }
                if !hasTarget, let target = aim.target, point.isInside(target.frame) {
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
                    if !crossing, let target = aim.target, identity == target.identity {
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
                if let refusal = check(path.source, at: path.start) { return refusal }
                if let destination = path.destination, let end = path.end {
                    if let refusal = check(destination, at: end) { return refusal }
                    guard let source else { return secure }
                    if let window = path.source.window, window.nativeWindow == destination.window?.nativeWindow, let frame = window.frame {
                        let obstructions = SystemMacVisualObstructionProbe().obstructions(over: frame, targetPID: window.pid)
                        guard MacRegionAim.pathIsClear(from: path.start, to: end, excluding: obstructions.map(\.frame)) else { return covered }
                    }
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
                    if let refusal = check(destination, at: end) { return refusal }
                    return check(path.source, at: path.start)
                }
            } else if event.phase == .up, dragging {
                if let window = path.source.window, let native = window.nativeWindow, let before = window.frame,
                   let now = try? MacAXAttributeRead.checkedFrame(native.element, context: context), now != before { return nil }
                return check(path.destination ?? path.source, at: point, moving: true)
            }
            return nil
        }
    }

    private func handGestureVerdict(
        _ state: HandGestureState, _ admission: HandGestureAdmission, body: [String: JSONValue], dragTravelMs: Int?,
        inputSignals: MacWaitSignals?, dragSelectionBefore: (target: MacAXActTarget, selection: NSRange)?, turn: Turn, context: MacOperationContext
    ) async -> MacControlResult {
        let (started, gesture, plan, textInput, checkedTextInput) = (
            state.started, state.gesture, state.plan, state.textInput, state.checkedTextInput)
        let (defersVisualVerification, beforeView, requiredFront, surfacePid, surfaceWindowBefore, selectsAll, selectionTarget) = (
            admission.defersVisualVerification, admission.beforeView, admission.requiredFront, admission.surfacePid,
            admission.surfaceWindowBefore, admission.selectsAll, admission.selectionTarget)
        if let popup = admission.pressedPopup, state.emittedEvents > 0, let inputSignals {
            _ = await macSettle("popup_closed", signals: inputSignals, patience: 0.5) {
                Task.isCancelled || !SystemMacVisualObstructionProbe.windows().contains { $0.number == popup }
            }
        }
        if let input = textInput, let text = body["text"]?.stringValue, let inputSignals,
           let pid = requiredFront ?? accessibilitySource(context: context).frontmostApp()?.processIdentifier {
            _ = await waitForTextInput(
                pid: pid, target: input.target, value: input.inserting(text), changedFrom: input, signals: inputSignals
            , context: context)
        }
        if selectsAll, let selectionTarget, let inputSignals,
           let pid = requiredFront ?? accessibilitySource(context: context).frontmostApp()?.processIdentifier {
            _ = await waitForTextInput(pid: pid, target: selectionTarget, selectedAll: true, signals: inputSignals, context: context)
        }
        let afterView = defersVisualVerification ? nil : visibleEvidence(await handleView([
            "max_marks": .int(60),
            "max_text_items": .int(80),
        ], context: context))
        if Task.isCancelled {
            if let refusal = handback(state, await executeHand([], action: "hand", body: body, turn: turn, context: context)) {
                return refusal
            }
        }
        let visibleChanged = beforeView != nil && afterView != nil && beforeView != afterView
        let declaration: MacActClosedLoop.DeclaredEffect = selectsAll ? .selectAll : checkedTextInput ? .text(textInput.flatMap { input in
            body["text"]?.stringValue.map { input.inserting($0) }
        }) : .surface(nil)
        var verdict = MacActClosedLoop.verify(declaration,
            value: (selectionTarget ?? textInput?.target).flatMap { accessibilityActSource(context: context).reread($0, context: context)?.value },
            valueBefore: selectionTarget == nil ? textInput?.value : nil,
            selection: selectionTarget.flatMap { accessibilityActSource(context: context).textInput($0, context: context)?.selection },
            processGone: (gesture == "key" ? surfacePid : surfaceWindowBefore?.window.pid).map { accessibilitySource(context: context).appInfo(pid: $0) == nil }
                ?? false,
            transition: surfaceWindowBefore?.change(context: context), redactingText: true)
        if let wheel = admission.wheel, state.emittedEvents > 0,
           let evidence = MacAXExecutionLane.sync({ wheel.bar.wheelReadback(delta: wheel.delta, context: context) }) {
            verdict = .init(status: "acted", note: evidence)
        }
        if verdict.status == "acted_unobserved", state.emittedEvents > 0, let carried = await carriedVerdict(state.carry) {
            verdict = carried
        }
        let keyPid = gesture == "key" ? surfacePid : nil
        if verdict.status == "acted_unobserved", let inputSignals,
           keyPid != nil && (surfaceWindowBefore != nil || admission.focus?.element != nil)
            || gesture == "click" && surfaceWindowBefore?.holdsTitleButton(x: body["x"]?.doubleValue, y: body["y"]?.doubleValue) == true {
            var change: MacActClosedLoop.ActClassification?
            _ = await macSettle("key_surface", signals: inputSignals, patience: 1.0) {
                guard !Task.isCancelled else { return true }
                if let moved = (keyPid.map { surfaceMoved(surfaceWindowBefore, pid: $0, context: context) }
                    ?? surfaceWindowBefore?.change(context: context)?.rawValue) ?? surfaceWindowBefore?.reshaped(context: context) {
                    change = MacActClosedLoop.ActClassification(status: "acted", note: moved)
                } else if let moved = admission.focus?.change(context: context) {
                    change = MacActClosedLoop.ActClassification(status: "acted", note: moved, observedOnly: true)
                }
                return change != nil
            }
            if let change { verdict = change }
        }
        if verdict.status == "acted_unobserved", let chrome = admission.chrome, let inputSignals {
            var answer: String?
            _ = await macSettle("chrome_answer", signals: inputSignals, patience: 1.0) {
                answer = Task.isCancelled ? nil : chrome.change(to: .read())
                return answer != nil || Task.isCancelled
            }
            if let answer { verdict = .init(status: "acted", note: answer) }
        }
        if verdict.status == "acted_unobserved", gesture == "double_click", let surface = surfaceWindowBefore, let inputSignals {
            var opened: String?
            _ = await macSettle("double_click_surface", signals: inputSignals, patience: 1.0) {
                guard !Task.isCancelled else { return true }
                opened = surfaceMoved(surface, pid: surface.window.pid, context: context)
                return opened != nil
            }
            if let opened { verdict = .init(status: "acted", note: opened) }
        }
        if verdict.status == "acted_unobserved", let before = dragSelectionBefore {
            let source = accessibilityActSource(context: context)
            var read = source.textInput(before.target, context: context)
            if gesture != "drag", let inputSignals {
                _ = await macSettle("click_selection", signals: inputSignals, patience: 0.5) {
                    guard !Task.isCancelled else { return true }
                    read = source.textInput(before.target, context: context)
                    return read.map { Self.clickSelectionSettled($0, gesture: gesture) } ?? true
                }
            }
            if let after = read?.selection, after != before.selection, after.length > 0 {
                verdict = .init(status: "acted", note: (gesture == "drag" ? "The dragged-over text" : "The clicked text")
                    + " is selected: \(after.length) characters (was \(before.selection.length)).")
            }
        }

        return MacControlResult(
            ok: true,
            action: "hand",
            output: .object([
                "status": .string(visibleChanged ? "emitted_observed" : "emitted_unobserved"),
                "gesture": .string(gesture),
                "steps": .int(Int64(plan.count)),
                "requested_events_emitted": .int(Int64(state.emittedEvents)),
                "visible_changed": .bool(visibleChanged),
                "visual_verification_deferred": .bool(defersVisualVerification),
                "hit_window_matched": .bool(surfaceWindowBefore != nil && surfaceWindowBefore?.window.nativeWindow == context.sightedHandWindow?.nativeWindow),
                "drag_travel_ms": dragTravelMs.map { .int(Int64($0)) } ?? .null,
                "holding": body["holding"] ?? .null,
                "button": body["button"] ?? .null,
                "hand_neutral": .bool(MacHandRepertoire.isBalanced(plan)),
            ].merging(verdict.receipt) { _, new in new }),
            error: nil,
            durationMs: Int(now().timeIntervalSince(started) * 1000)
        )
    }

    private func surfaceMoved(_ surface: MacWindowSurface?, pid: Int32, context: MacOperationContext) -> String? {
        if let change = surface?.change(context: context) { return change.rawValue }
        if let front = accessibilitySource(context: context).frontmostApp(), front.processIdentifier != pid {
            return "\(front.name) came to the front."
        }
        guard let focused = accessibilityActSource(context: context).focusedWindow(pid: pid, context: context),
              focused.identity.nativeWindow != surface?.window.nativeWindow else { return nil }
        return surface == nil ? "A window of the app came to the front." : "Another window of the app came to the front."
    }

    static func clickSelectionSettled(_ input: MacAXTextInput, gesture: String) -> Bool {
        guard input.selection.length > 0 else { return false }
        guard gesture == "triple_click" else { return true }
        let text = input.value as NSString
        guard NSMaxRange(input.selection) <= text.length else { return true }
        let paragraph = text.paragraphRange(for: input.selection)
        var content = paragraph
        while content.length > 0, let last = Unicode.Scalar(text.character(at: NSMaxRange(content) - 1)),
              CharacterSet.newlines.contains(last) { content.length -= 1 }
        return input.selection.location == paragraph.location && NSMaxRange(input.selection) >= NSMaxRange(content)
    }

    private func visibleEvidence(_ result: MacControlResult) -> [String: JSONValue]? {
        guard result.ok, case .object(let output) = result.output else { return nil }
        return [
            "app": output["app"] ?? .null,
            "window_title": output["window_title"] ?? .null,
            "marks": output["marks"] ?? .null,
            "text": output["text"] ?? .null,
            "image": output["image"] ?? .null,
        ]
    }

    private func handback(
        _ state: HandGestureState, _ execution: (emitted: Int, recovery: Int, refusal: MacControlResult?)
    ) -> MacControlResult? {
        state.emittedEvents += execution.emitted
        guard let refusal = execution.refusal else { return nil }
        var output: [String: JSONValue] = [:]
        if case .object(let existing) = refusal.output { output = existing }
        output["gesture"] = .string(state.gesture)
        output["steps"] = .int(Int64(state.plan.count))
        output["requested_events_emitted"] = .int(Int64(state.emittedEvents))
        output["recovery_events_emitted"] = .int(Int64(execution.recovery))
        output["effects"] = .string(state.emittedEvents > 0 ? "unknown" : "none")
        output["effects_may_have_occurred"] = .bool(state.emittedEvents > 0)
        return MacControlResult(ok: false, action: "hand", output: .object(output),
                                error: refusal.error, durationMs: Int(now().timeIntervalSince(state.started) * 1000),
                                httpStatus: 409, verification: .unverified)
    }

    private func imageMiss(_ state: HandGestureState, _ step: MacHandStep, context: MacOperationContext) -> MacControlResult? {
        let pointer: MacMouseEvent? = switch step {
        case .mouse(let event): event
        case .scroll: state.plan.lazy.compactMap { planned -> MacMouseEvent? in
            guard case .mouse(let event) = planned else { return nil }
            return event
        }.first
        default: nil
        }
        guard let imageCapture = state.imageCapture, let event = pointer, event.phase != .drag,
              event.phase != .up || state.pressedOver == nil || state.gesture == "drag" else { return nil }
        guard let point = MacPointerPosition(x: event.x, y: event.y) else {
            return injectionRefusal(action: "hand", error: MacLookFrameStore.ResolveFailure.staleFrame.rawValue,
                extra: ["requested_events_emitted": .int(Int64(state.emittedEvents)),
                        "effects_may_have_occurred": .bool(state.emittedEvents > 0),
                        "guidance": .string("The image point is not finite; look again with pixels:true.")])
        }
        if state.gesture == "drag", event.phase == .up, state.pressedOver == nil, !imageCapture.shows(point) { return nil }
        let start = state.gesture == "drag" && event.phase == .up ? state.plan.lazy.compactMap { step -> MacPointerPosition? in
            guard case .mouse(let down) = step, down.phase == .down else { return nil }
            return MacPointerPosition(x: down.x, y: down.y)
        }.first : nil
        guard let failure = imageCapture.refusal(at: point, now: now(), carriedFrom: start,
                                                 pressedOver: event.phase == .up ? state.pressedOver : nil, context: context) else { return nil }
        return injectionRefusal(action: "hand", error: failure.code, extra: [
            "requested_events_emitted": .int(Int64(state.emittedEvents)),
            "effects_may_have_occurred": .bool(state.emittedEvents > 0),
            "guidance": .string(failure.reason),
        ])
    }
}

private final class HandGestureState {
    let started: Date
    let gesture: String
    let plan: [MacHandStep]
    var emittedEvents = 0
    var textInput: MacAXTextInput?
    var textFocus: MacAXActTarget?
    var checkedTextInput = false
    var typeAhead = false
    var clickTarget: (pid: Int32, element: MacAXActTarget?, point: CGPoint)?
    var imageCapture: MacImageCapture?
    var carry: MacHandCarry?
    var pressedOver: Set<Int>?

    init(started: Date, gesture: String, plan: [MacHandStep]) {
        self.started = started
        self.gesture = gesture
        self.plan = plan
    }
}
