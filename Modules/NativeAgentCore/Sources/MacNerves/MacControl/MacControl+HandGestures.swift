import Darwin
import Foundation
import CoreGraphics
import ApplicationServices
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MacControl+HandGestures.swift` | Plan balanced hand gestures, admit the target, deliver input and read its effect |

extension MacControl {
    func handleHand(_ body: [String: JSONValue], turn: Turn, context: MacOperationContext) async -> MacControlResult {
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
        let planned: GesturePlan
        switch handGesturePlan(gesture: gesture, button: button, body: body, waitMs: waitMs,
                               suppliedTravelMs: suppliedTravelMs, context: context) {
        case .refused(let refusal): return refusal
        case .planned(let value): planned = value
        }
        let plan = planned.steps, chords = planned.chords
        let outside = Self.goesToTheSystem(gesture, plan, context: context)
        guard let context = context.deliveringInput(toSystem: outside) else {
            return injectionRefusal(action: "hand", error: "outside_window",
                extra: ["guidance": .string("That gesture needs the system pointer."), "effects": .string("none"),
                        "requested_events_emitted": .int(0)])
        }
        if outside, let refusal = await stepAside(action: "hand", turn: turn) { return refusal }
        let state = HandGestureState(started: started, gesture: gesture, plan: plan, chords: chords)
        let pid = context.sightedHandWindow?.pid ?? handTargetPID(plan, context: context)
        let held = await MacBodyNerve.holding(context.sightedHandWindow, pid: pid, turn: turn, context: context, expect: .hidInput) {
            let done = await context.keyed(plan.contains { $0.keyEvent != nil }) {
                await performHandGesture(state, dragTravelMs: planned.travelMs, body: body, turn: turn, context: context)
            }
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

    private static func goesToTheSystem(_ gesture: String, _ plan: [MacHandStep], context: MacOperationContext) -> Bool {
        guard let seat = context.seat else { return false }
        if ["hover", "move"].contains(gesture) || !seat.named && ["key", "hold_key", "key_down", "key_up"].contains(gesture) { return true }
        return plan.contains { step in
            guard let event = step.pointerEvent, event.phase == .down || event.phase == .move else { return false }
            return seat.leavesToTheSystem(CGPoint(x: event.x, y: event.y))
        }
    }

    func stepAside(action: String, turn: Turn) async -> MacControlResult? {
        do {
            try await PersonOnlyWindows.stepAsideForScreen(turn: turn)
            return nil
        } catch {
            return injectionRefusal(action: action, error: "display_obstructed",
                extra: ["message": .string(error.localizedDescription), "effects": .string("none")])
        }
    }

    func seated(on pid: pid_t, window: MacAXWindowIdentity? = nil, named: Bool, action: String, turn: Turn, context: MacOperationContext,
                _ act: (MacOperationContext) async -> MacControlResult) async -> MacControlResult {
        do {
            return try await MacSeat.holding(pid: pid, window: window?.nativeWindow, named: named, looking: context.looking, turn: turn, context: context, act).value
        } catch let refusal as MacAppActRefusal { return refusal.result(action: action) }
        catch {
            return injectionRefusal(action: action, error: error is MacWindowHolder.Taken ? "window_in_use" : "window_out_of_reach",
                extra: ["message": .string(error.localizedDescription), "effects": .string("none")])
        }
    }

    func handTargetPID(_ plan: [MacHandStep], context: MacOperationContext) -> pid_t? {
        if let seat = context.seat { return seat.pid }
        for case .mouse(let event) in plan where event.phase == .down {
            return MacAppActGate.pointPID(x: event.x, y: event.y)
        }
        return actingPID(context: context)
    }

    private func performHandGesture(_ state: HandGestureState, dragTravelMs: Int?, body: [String: JSONValue],
                                    turn: Turn, context: MacOperationContext) async -> MacControlResult {
        let gesture = state.gesture
        let admission: HandGestureAdmission
        switch await handGestureAdmission(state, body: body, turn: turn, context: context) {
        case .refused(let refusal): return refusal
        case .admitted(let admitted): admission = admitted
        }
        if let carry = state.carry {
            return await carried(carry, gesture: gesture, steps: state.plan.count, started: state.started, turn: turn, context: context)
        }
        let inputSignals = ["type", "click_type"].contains(gesture)
            || admission.pressedPopup != nil || admission.chrome != nil || admission.wheel != nil || admission.saving != nil || admission.watch != nil
            ? MacWaitSignals(effects: effectObserverSource, activation: defaultMacAppActivationObserverSource(),
                pid: actingPID(context: context)) : nil
        defer { inputSignals?.stop() }
        if let refusal = await handGestureEmission(state, admission, body: body, inputSignals: inputSignals, turn: turn,
            context: context) {
            return refusal
        }
        return await handGestureVerdict(state, admission, body: body, dragTravelMs: dragTravelMs, inputSignals: inputSignals,
            turn: turn, context: context)
    }

    private struct GesturePlan {
        var steps: [MacHandStep]
        var chords: [MacKeyChord] = []
        var travelMs: Int?
    }

    private enum GesturePlanning {
        case planned(GesturePlan)
        case refused(MacControlResult)
    }

    private func handGesturePlan(
        gesture: String, button: MacMouseButton, body: [String: JSONValue], waitMs: Int, suppliedTravelMs: Int?,
        context: MacOperationContext
    ) -> GesturePlanning {
        func refuse(_ error: String) -> GesturePlanning {
            .refused(injectionRefusal(action: "hand", error: error, status: 400))
        }
        var plan: GesturePlan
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
                    return refuse("gesture needs finite x/y")
                }
                let count = gesture == "triple_click" ? 3 : gesture == "double_click" ? 2 : 1
                var steps = MacHandRepertoire.click(button: button, at: at, count: count)
                if gesture == "click_type" {
                    guard let text = body["text"]?.stringValue, !text.isEmpty else {
                        return refuse("click_type needs text")
                    }
                    _ = try MacKeySyntax.validateText(text)
                    steps += MacHandRepertoire.type(text: text)
                }
                plan = GesturePlan(steps: steps)
            case "type":
                guard let text = body["text"]?.stringValue, !text.isEmpty else {
                    return refuse("type needs text")
                }
                _ = try MacKeySyntax.validateText(text)
                plan = GesturePlan(steps: MacHandRepertoire.type(text: text))
            case "hover":
                guard let at = point() else {
                    return refuse("hover needs finite x/y")
                }
                plan = GesturePlan(steps: MacHandRepertoire.hover(at: at, dwellMs: waitMs))
            case "move":
                guard let at = point() else {
                    return refuse("move needs finite x/y")
                }
                plan = GesturePlan(steps: MacHandRepertoire.move(to: at))
            case "hold":
                guard let at = point() else {
                    return refuse("hold needs finite x/y")
                }
                plan = GesturePlan(steps: MacHandRepertoire.pressAndHold(button: button, at: at, holdMs: waitMs))
            case "drag":
                guard let start = point(), let end = point("to_x", "to_y") else {
                    return refuse("drag needs finite x/y and to_x/to_y")
                }
                let dragTravelMs = suppliedTravelMs
                let steps = try MacHandRepertoire.drag(
                    button: button,
                    from: start,
                    to: end,
                    steps: dragTravelMs.map { max(4, min(60, $0 / 16)) } ?? 18,
                    holdMs: dragTravelMs == nil ? min(waitMs, 1_500) : 0,
                    travelMs: dragTravelMs ?? MacHandRepertoire.reachMilliseconds(from: start, to: end)
                )
                plan = GesturePlan(steps: steps, travelMs: dragTravelMs)
            case "scroll":
                guard let at = point() else {
                    return refuse("scroll needs finite x/y")
                }
                let dy = max(-120, min(body["dy"]?.integerValue.flatMap(Int.init(exactly:)) ?? -6, 120))
                let dx = max(-120, min(body["dx"]?.integerValue.flatMap(Int.init(exactly:)) ?? 0, 120))
                plan = GesturePlan(steps: MacHandRepertoire.move(to: at)
                    + MacHandRepertoire.scroll(at: at, dx: Int32(dx), dy: Int32(dy), unit: .line))
            case "key":
                guard let keys = body["keys"]?.stringValue else {
                    return refuse("key needs keys")
                }
                let chords = try MacKeySyntax.parseChords(keys)
                plan = GesturePlan(steps: chords.flatMap(MacHandRepertoire.chord), chords: chords)
            case "hold_key", "key_down", "key_up":
                guard let keys = body["keys"]?.stringValue else {
                    return refuse("\(gesture) needs a held key set")
                }
                let held = try MacKeySyntax.parseHeldKeys(keys)
                var steps = MacHandRepertoire.hold(
                    modifiers: held.modifiers,
                    keys: held.keys,
                    whileDoing: gesture == "hold_key" ? [.wait(.milliseconds(waitMs))] : []
                )
                if gesture != "hold_key" {
                    guard context.holdsAcrossCalls else {
                        return refuse("\(gesture) holds a key across calls only inside a watch")
                    }
                    steps = steps.filter { $0.keyEvent?.down == (gesture == "key_down") }
                }
                plan = GesturePlan(steps: steps)
            default:
                return refuse("unknown gesture: \(gesture)")
            }

            if let rawHolding = body["holding"]?.stringValue?
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !rawHolding.isEmpty {
                guard gesture != "hold_key" else {
                    return refuse("holding cannot wrap another keyboard hold gesture")
                }
                let held = try MacKeySyntax.parseHeldKeys(rawHolding)
                plan.steps = MacHandRepertoire.hold(modifiers: held.modifiers, keys: held.keys, whileDoing: plan.steps)
            }
        } catch {
            return refuse("invalid gesture: \(error)")
        }
        guard !plan.steps.isEmpty, MacHandRepertoire.isBalanced(plan.steps) || ["key_down", "key_up"].contains(gesture) else {
            return refuse("gesture plan was empty or unbalanced")
        }
        return .planned(plan)
    }

    private enum HandGestureAdmissionStep {
        case refused(MacControlResult)
        case admitted(HandGestureAdmission)
    }

    private struct HandGestureAdmission {
        let defersVisualVerification: Bool
        let beforeView: [String: JSONValue]?
        let surfaceWindowBefore: MacAXNativeElementIdentity?
        let requiredIdentity: MacAXWindowIdentity?
        let wheel: (scroller: MacScroller?, direction: MacActScrollDirection)?
        let pressedPopup: Int?
        let chrome: MacChromeAnswer?
        let watch: MacThingWatch?
        let saving: MacSavedFile?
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

        let surfacePid = ["click", "double_click", "triple_click", "hold", "drag", "key"].contains(gesture)
            ? handTargetPID(plan, context: context) : nil
        let requiredIdentity: MacAXWindowIdentity?
        if let frameID = body["require_frame_id"]?.stringValue {
            guard let identity = await lookFrameStore.frame(frameId: frameID, context: context)?.windowIdentity,
                  identity.pid == actingPID(context: context) else {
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
        let hit = MacWindowSurface.standing(hitWindow, context: context)
        let surfaceWindowBefore = expected == nil || expected?.nativeWindow == hit ? hit : nil
        if !state.chords.isEmpty, body["holding"] == nil {
            context.keyBurst?.captureInsertion(chords: state.chords, source: source, context: context)
        }
        if gesture == "drag" { state.carry = handCarry(plan, context: context) }
        for step in plan {
            if let refusal = imageMiss(state, step, context: context) { return .refused(refusal) }
        }
        var wheel: (MacScroller?, MacActScrollDirection)?
        if gesture == "scroll", let pid = actingPID(context: context), case .mouse(let point)? = plan.first,
           plan.count == 2, case .scroll(let event) = plan[1],
           event.modifiers.isEmpty, (event.deltaX == 0) != (event.deltaY == 0),
           let source = accessibilitySource(context: context) as? SystemMacAXElementSource,
           let acts = accessibilityActSource(context: context) as? SystemMacAXActSource {
            let element = acts.elementAtPosition(x: point.x, y: point.y, pid: pid, context: context).flatMap { acts.element($0.handle) }
            wheel = (element.flatMap { MacScroller.capture(source: source, element: $0, horizontal: event.deltaX != 0, context: context) },
                     event.deltaX == 0 ? (event.deltaY > 0 ? .up : .down) : event.deltaX > 0 ? .left : .right)
        }
        let pressedPopup: Int? = if gesture == "click", let pid = surfacePid,
            let x = body["x"]?.numberValue(coercingStrings: false, finiteOnly: true),
            let y = body["y"]?.numberValue(coercingStrings: false, finiteOnly: true),
            let top = context.seat?.top(at: CGPoint(x: x, y: y))
                ?? SystemMacVisualObstructionProbe.inputTop(in: SystemMacVisualObstructionProbe.windows(), x: x, y: y),
            top.ownerPID == pid, top.layer > 0 || context.pointerPath?.picture?.capture.isPopup(top.number) == true { top.number } else { nil }
        let chrome: MacChromeAnswer? = if ["click", "double_click"].contains(gesture),
            let x = body["x"]?.numberValue(coercingStrings: false, finiteOnly: true),
            let y = body["y"]?.numberValue(coercingStrings: false, finiteOnly: true),
            SystemMacVisualObstructionProbe.onSystemChrome(x: x, y: y) { MacChromeAnswer.read() } else { nil }
        let savePanel: (panel: MacFilePanel, pid: Int32)? = if gesture == "click", body["button"]?.stringValue?.lowercased() != "right",
            let pid = surfacePid, let acts = source as? SystemMacAXActSource,
            let x = body["x"]?.numberValue(coercingStrings: false, finiteOnly: true),
            let y = body["y"]?.numberValue(coercingStrings: false, finiteOnly: true),
            let hit = acts.elementAtPosition(x: x, y: y, pid: pid, context: context), hit.role == kAXButtonRole,
            let panel = filePanel(holding: hit, context: context), panel.saves, panel.commits { (panel, pid) } else { nil }
        var saving: MacSavedFile?
        if let savePanel {
            saving = await MacSavedFile.aim(window: nil, panel: savePanel.panel, pid: savePanel.pid, turn: turn, context: context)
        }
        let titleWindow = gesture != "key" && MacWindowSurface.holdsTitleButton(hit,
            x: body["x"]?.doubleValue, y: body["y"]?.doubleValue, context: context) ? hit : nil
        let asksWindow = gesture == "key" || titleWindow != nil
        let selecting: MacWindowThing.SelectionReach? = switch gesture {
        case "double_click", "drag": .part
        case "triple_click": .paragraph
        default: nil
        }
        let settles = asksWindow || selecting != nil || !context.holdsAcrossCalls && ["click", "hold", "hold_key"].contains(gesture)
        let watch = settles && state.carry == nil && chrome == nil && saving == nil
            ? MacThingWatch(pid: surfacePid ?? handTargetPID(plan, context: context), askedOfWindow: asksWindow, titleWindow: titleWindow, selecting: selecting, context: context) : nil
        return .admitted(HandGestureAdmission(
            defersVisualVerification: defersVisualVerification, beforeView: beforeView,
            surfaceWindowBefore: surfaceWindowBefore,
            requiredIdentity: requiredIdentity, wheel: wheel, pressedPopup: pressedPopup, chrome: chrome, watch: watch, saving: saving))
    }

    private func handGestureEmission(
        _ state: HandGestureState, _ admission: HandGestureAdmission, body: [String: JSONValue], inputSignals: MacWaitSignals?,
        turn: Turn, context: MacOperationContext
    ) async -> MacControlResult? {
        let (gesture, plan) = (state.gesture, state.plan)
        let requiredIdentity = admission.requiredIdentity
        let start = requiredIdentity == nil ? 0 : handInputCounts(context: context).posted
        let execution = await executeHand(plan, action: "hand", body: body, prepare: { step in
            if Task.isCancelled { return injectionRefusal(action: "hand", error: "gesture_cancelled") }
            switch step {
            case .key(let event):
                if event.unicodeText != nil, !state.checkedTextInput, !state.typeAhead {
                    guard let inputSignals else { return injectionRefusal(action: "hand", error: "text_observer_unavailable") }
                    guard let pid = actingPID(context: context) else {
                        return injectionRefusal(action: "hand", error: "front_unknown")
                    }
                    if gesture != "click_type", !MacSeat.menus(of: pid).isEmpty {
                        state.typeAhead = true
                        return nil
                    }
                    state.checkedTextInput = true
                    if gesture == "click_type", state.clickTarget?.pid != pid {
                        return injectionRefusal(action: "hand", error: "owner_changed_apps")
                    }
                    let editorBefore = gesture == "click_type" ? state.clickTarget?.element : nil
                    state.textFocus = await waitForTextFocus(
                        pid: pid, target: editorBefore, clickPoint: state.clickTarget?.point, signals: inputSignals
                    , context: context)
                    guard let textFocus = state.textFocus else {
                        return injectionRefusal(action: "hand", error: "text_editor_not_ready", extra: [
                            "text_events_emitted": .int(0),
                            "guidance": .string("The editor has not acquired text focus yet. No text was typed; inspect the app before continuing."),
                        ])
                    }
                    state.textInput = accessibilityActSource(context: context).textInput(textFocus, context: context)
                    if Task.isCancelled { return injectionRefusal(action: "hand", error: "gesture_cancelled") }
                    if let refusal = await attentionActionRefusal(action: "hand", body: body, turn: turn, context: context) {
                        return refusal
                    }
                    guard actingPID(context: context) == pid else {
                        return injectionRefusal(action: "hand", error: "owner_changed_apps")
                    }
                }
            case .mouse(let event):
                if gesture == "click_type", event.phase == .down {
                    guard let pid = actingPID(context: context) else {
                        return injectionRefusal(action: "hand", error: "front_unknown")
                    }
                    let target = accessibilityActSource(context: context).elementAtPosition(x: event.x, y: event.y, pid: pid, context: context)
                    state.clickTarget = (pid, target, CGPoint(x: event.x, y: event.y))
                }
            default: break
            }
            return nil
        }, reshape: { step in
            guard state.gesture == "drag", !state.letGo, let pressedOver = state.pressedOver, case .mouse(let event) = step, event.phase == .up
            else { return nil }
            state.letGo = true
            let (steps, refusal) = await draggedRelease(event, pressedOver: pressedOver, context: context)
            state.dropRefusal = refusal
            return steps
        }, turn: turn, context: context) { step in
            if let requiredIdentity {
                guard let focused = accessibilityActSource(context: context).focusedWindow(pid: requiredIdentity.pid, context: context),
                      case .matched = MacAXWindowIdentity.match(requiredIdentity, among: [(focused, focused.identity)]) else {
                    let emitted = handInputCounts(context: context).posted - start
                    return injectionRefusal(action: "hand", error: "front_window_changed", extra: [
                        "guidance": .string("front_window_changed: the app's focused window is no longer the window I looked at"
                            + (emitted > 0 ? ". I stopped after sending \(emitted) input event\(emitted == 1 ? "" : "s")."
                                : ". Nothing was sent."))])
                }
            }
            if case .key(let event) = step {
                if let input = state.textFocus, event.down,
                   let pid = actingPID(context: context),
                   accessibilityActSource(context: context).focusedElement(pid: pid, context: context)?.handle != input.handle
                    || !accessibilityActSource(context: context).acceptsTextInput(input, context: context) {
                    return injectionRefusal(action: "hand", error: "focus_moved")
                }
            }
            if let refusal = imageMiss(state, step, pressing: body["holding"] == nil ? admission.watch : nil, context: context) { return refusal }
            if gesture == "drag", case .mouse(let event) = step, event.phase == .down {
                state.pressedOver = Set(SystemMacVisualObstructionProbe.windows().map(\.number))
            }
            return nil
        }
        return handback(state, (execution.emitted, execution.recovery, execution.refusal ?? state.dropRefusal))
    }

    private func handGestureVerdict(
        _ state: HandGestureState, _ admission: HandGestureAdmission, body: [String: JSONValue], dragTravelMs: Int?,
        inputSignals: MacWaitSignals?, turn: Turn, context: MacOperationContext
    ) async -> MacControlResult {
        let (started, gesture, plan, textInput, checkedTextInput) = (
            state.started, state.gesture, state.plan, state.textInput, state.checkedTextInput)
        let (defersVisualVerification, beforeView, surfaceWindowBefore) = (
            admission.defersVisualVerification, admission.beforeView, admission.surfaceWindowBefore)
        if let popup = admission.pressedPopup, state.emittedEvents > 0, let inputSignals {
            _ = await macSettle("popup_closed", signals: inputSignals, patience: 0.5) {
                Task.isCancelled || !SystemMacVisualObstructionProbe.windows(including: CGWindowID(popup)).contains { $0.onScreen }
            }
        }
        if let input = textInput, let text = body["text"]?.stringValue, let inputSignals,
           let pid = actingPID(context: context) {
            _ = await waitForTextInput(
                pid: pid, target: input.target, value: input.inserting(text), changedFrom: input, signals: inputSignals
            , context: context)
        }
        let typed = body["text"]?.stringValue
        var verdict = checkedTextInput
            ? MacActClosedLoop.verify(.text(textInput.flatMap { input in typed.map { input.inserting($0) } }),
                value: textInput.flatMap { accessibilityActSource(context: context).reread($0.target, context: context)?.value },
                valueBefore: textInput?.value, redactingText: true)
            : MacActClosedLoop.verify(.surface(nil))
        if verdict.status == "acted_unobserved", let wheel = admission.wheel, state.emittedEvents > 0, let inputSignals {
            verdict = MacScroller.unread
            if let scroller = wheel.scroller {
                _ = await macSettle("wheel", signals: inputSignals, patience: Double(MacActClosedLoop.defaultWaitMs) / 1000) {
                    verdict = scroller.judged(wheel.direction, context: context)
                    return verdict.status == "acted"
                }
            }
        }
        var savedFile: MacSavedFile.Seen?
        if let saving = admission.saving, state.emittedEvents > 0, let inputSignals {
            _ = await macSettle("pointer_save", signals: inputSignals, patience: Double(MacActClosedLoop.navigationWaitMs) / 1000) {
                savedFile = await saving.seen(context: context)
                return savedFile?.endsObservation == true
            }
            if let savedFile { verdict = savedFile.verdict }
        }
        if verdict.status == "acted_unobserved", let chrome = admission.chrome, let inputSignals {
            var answer: String?
            _ = await macSettle("chrome_answer", signals: inputSignals, patience: 1.0) {
                answer = Task.isCancelled ? nil : chrome.change(to: .read())
                return answer != nil || Task.isCancelled
            }
            if let answer { verdict = .init(status: "acted", note: answer) }
        }
        if verdict.status == "acted_unobserved", let watch = admission.watch, state.emittedEvents > 0, let inputSignals {
            let patience = watch.askedOfWindow || ["double_click", "triple_click"].contains(gesture) ? 1.0 : Double(MacActClosedLoop.defaultWaitMs) / 1000
            let unseen = verdict
            _ = await macSettle("\(gesture)_answer", signals: inputSignals, patience: patience, quiet: MacThingWatch.quiet) {
                guard !Task.isCancelled else { return true }
                let answer = watch.answer(context: context)
                verdict = answer?.verdict ?? unseen
                return answer?.ends == true
            }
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
                "hit_window_matched": .bool(surfaceWindowBefore != nil && surfaceWindowBefore == context.sightedHandWindow?.nativeWindow),
                "drag_travel_ms": dragTravelMs.map { .int(Int64($0)) } ?? .null,
                "holding": body["holding"] ?? .null,
                "button": body["button"] ?? .null,
                "hand_neutral": .bool(MacHandRepertoire.isBalanced(plan)),
                "saved_file": savedFile?.receipt ?? .null,
            ].merging(verdict.receipt) { _, new in new }),
            error: nil,
            durationMs: Int(now().timeIntervalSince(started) * 1000)
        )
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

    private func imageMiss(_ state: HandGestureState, _ step: MacHandStep, pressing: MacThingWatch? = nil, context: MacOperationContext) -> MacControlResult? {
        guard let picture = context.pointerPath?.picture, let event = step.pointerEvent, event.phase != .drag,
              event.phase != .up || state.gesture == "drag" && picture.end != nil && state.carry == nil && state.pressedOver == nil,
              let point = MacPointerPosition(x: event.x, y: event.y),
              let failure = picture.capture.refusal(at: point, in: event.phase == .up ? picture.end : picture.start, now: now(), context: context,
                click: picture.click, pressing: event.phase == .down && event.button == .left ? pressing : nil)
        else { return nil }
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
    let chords: [MacKeyChord]
    var emittedEvents = 0
    var textInput: MacAXTextInput?
    var textFocus: MacAXActTarget?
    var checkedTextInput = false
    var typeAhead = false
    var clickTarget: (pid: Int32, element: MacAXActTarget?, point: CGPoint)?
    var letGo = false
    var dropRefusal: MacControlResult?
    var carry: MacHandCarry?
    var pressedOver: Set<Int>?

    init(started: Date, gesture: String, plan: [MacHandStep], chords: [MacKeyChord]) {
        self.chords = chords
        self.started = started
        self.gesture = gesture
        self.plan = plan
    }
}
