import Darwin
import Foundation
import CoreGraphics
import ApplicationServices
import NativeAgentCore
import PersistenceCore
// Blueprint: | `SwiftNativeMacControl+HandGestures.swift` | Plan, admit, emit and adjudicate a requested hand gesture |

extension SwiftNativeMacControl {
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
                  ["click", "double_click", "hold", "drag"].contains(gesture) else {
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
        if let refusal = handGesturePlan(gesture: gesture, button: button, body: body, waitMs: waitMs,
            suppliedTravelMs: suppliedTravelMs, plan: &plan, dragTravelMs: &dragTravelMs, context: context) {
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

        let state = HandGestureState(started: started, gesture: gesture, plan: plan)
        let pid = context.sightedHandWindow?.pid ?? handTargetPID(plan, context: context)
        let held = await MacBodyNerve.holding(context.sightedHandWindow, pid: pid, turn: turn, context: context, expect: .hidInput) {
            await performHandGesture(state, dragTravelMs: dragTravelMs, body: body, turn: turn, context: context)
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
        let textSignals = ["type", "click_type"].contains(gesture)
            ? MacWaitSignals(effects: effectObserverSource, activation: defaultMacAppActivationObserverSource(),
                pid: admission.requiredFront ?? accessibilitySource(context: context).frontmostApp()?.processIdentifier) : nil
        defer { textSignals?.stop() }
        // A drag over text proves itself in the focused element's selection: read it before the hand moves.
        let dragSelectionBefore: (target: MacAXActTarget, selection: NSRange)? = gesture == "drag"
            ? (admission.requiredFront ?? accessibilitySource(context: context).frontmostApp()?.processIdentifier).flatMap { pid in
                accessibilityActSource(context: context).focusedElement(pid: pid, context: context).flatMap { target in
                    accessibilityActSource(context: context).textInput(target, context: context).map { (target, $0.selection) }
                }
            } : nil
        if let refusal = await handGestureEmission(state, admission, body: body, textSignals: textSignals, turn: turn,
            context: context) {
            return refusal
        }
        return await handGestureVerdict(state, admission, body: body, dragTravelMs: dragTravelMs, textSignals: textSignals,
            dragSelectionBefore: dragSelectionBefore, turn: turn, context: context)
    }

    private func handGesturePlan(
        gesture: String, button: MacMouseButton, body: [String: JSONValue], waitMs: Int, suppliedTravelMs: Int?,
        plan: inout [MacHandStep], dragTravelMs: inout Int?, context: MacOperationContext
    ) -> MacControlResult? {
        func point(_ xKey: String = "x", _ yKey: String = "y") -> CGPoint? {
            guard let x = body[xKey]?.numberValue(coercingStrings: false, finiteOnly: true), let y = body[yKey]?.numberValue(coercingStrings: false,
                finiteOnly: true),
                  x.isFinite, y.isFinite, abs(x) <= 100_000, abs(y) <= 100_000 else { return nil }
            return CGPoint(x: x, y: y)
        }
        do {
            switch gesture {
            case "click", "double_click", "click_type":
                guard let at = point() else {
                    return injectionRefusal(action: "hand", error: "gesture needs finite x/y", status: 400)
                }
                let count = gesture == "double_click" ? 2 : 1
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
                    travelMs: dragTravelMs ?? 0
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
                plan = try MacKeySyntax.parseChords(keys).flatMap(MacHandRepertoire.chord)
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
                // Only a watch binding can retain a held key beyond this call.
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
                // Pointer hold + held keys is one balanced coordinated gesture. Only nesting a second KEY hold conflicts with the outer set.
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
        let executionPlan: [MacHandStep]
        let beforeView: [String: JSONValue]?
        let requiredFront: Int32?
        let surfacePid: Int32?
        let surfaceWindowBefore: MacWindowSurface?
        let requiredWindow: Int?
        let requiredIdentity: MacAXWindowIdentity?
        let selectsAll: Bool
        let selectionTarget: MacAXActTarget?
        let wheel: (bar: MacDocumentScrollRestoration, delta: Int32)?
    }

    private func handGestureAdmission(
        _ state: HandGestureState, body: [String: JSONValue], turn: Turn, context: MacOperationContext
    ) async -> HandGestureAdmissionStep {
        let (gesture, plan) = (state.gesture, state.plan)
        // When the composed act owns both observations, this hand reports emission only; its caller owns verification and all injection gates still apply.
        let defersVisualVerification = body["defer_visual_verification"] == .bool(true)
        // Establish scroll evidence after the positioning move so a hover highlight cannot verify an inert wheel gesture.
        var executionPlan = plan
        if gesture == "scroll", let step = executionPlan.first, case .mouse = step {
            if let refusal = handback(state, await executeHand([step], action: "hand", body: body, turn: turn, context: context)) {
                return .refused(refusal)
            }
            executionPlan.removeFirst()
        }

        let beforeView = defersVisualVerification ? nil : visibleEvidence(await handleView([
            "max_marks": .int(60),
            "max_text_items": .int(80),
        ], context: context))

        // Recheck the foreground PID per event so a person switching apps mid-act cannot receive agent input in the new app.
        let requiredFront = context.requiredFrontPid
        let surfacePid = ["click", "double_click", "key"].contains(gesture)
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
        let hitWindow = surfacePid.flatMap { pid in MacAXExecutionLane.sync { windowAtInput(pid) } }
        let expected = context.sightedHandWindow ?? requiredIdentity
        if gesture != "key", body["image_frame"] == nil, let native = expected?.nativeWindow, let hit = hitWindow?.nativeWindow, hit != native {
            return .refused(injectionRefusal(action: "hand", error: "front_window_changed", extra: ["requested_events_emitted": .int(0)]))
        }
        let surfaceWindowBefore = expected == nil || expected?.nativeWindow == hitWindow?.nativeWindow ? MacWindowSurface(hitWindow, context: context) : nil
        let chords = gesture == "key" ? body["keys"]?.stringValue.flatMap { try? MacKeySyntax.parseChords($0) } : nil
        let selectsAll = chords?.count == 1 && chords?.first?.keyCode == 0x00 && chords?.first?.modifiers == .command
        let selectionTarget = selectsAll ? accessibilitySource(context: context).frontmostApp().flatMap {
            accessibilityActSource(context: context).focusedElement(pid: $0.processIdentifier, context: context)
        } : nil
        // Every point is checked before the first event too, so a drag that would end on another window never presses the button.
        if let requiredFront, let requiredWindow, let missed = executionPlan.lazy.compactMap({ step -> String? in
            guard case .mouse = step else { return nil }
            return self.watchedWindowMiss(step, window: requiredWindow, pid: requiredFront, context: context)
        }).first {
            return .refused(injectionRefusal(action: "hand", error: missed, extra: ["requested_events_emitted": .int(0)]))
        }
        // Freeze the session's selected image once. Never rebind an implicit point to a newer image while this gesture is suspended.
        let imageCapture: MacImageCapture?
        if let imageID = body["image_frame"]?.stringValue {
            guard let capture = MacImageFrames.frame(imageID, turn: turn)?.geometry.capture else {
                return .refused(injectionRefusal(action: "hand", error: MacLookFrameStore.ResolveFailure.staleFrame.rawValue,
                    extra: ["requested_events_emitted": .int(0),
                            "guidance": .string("That image has no capture identity. Look again with pixels:true before pointing.")]))
            }
            imageCapture = capture
        } else { imageCapture = nil }
        state.imageCapture = imageCapture
        for step in executionPlan {
            if let refusal = imageMiss(state, step, context: context) { return .refused(refusal) }
        }
        var wheel: (MacDocumentScrollRestoration, Int32)?
        if gesture == "scroll", let pid = requiredFront, case .mouse(let point)? = plan.first,
           executionPlan.count == 1, case .scroll(let event) = executionPlan[0],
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
        return .admitted(HandGestureAdmission(
            defersVisualVerification: defersVisualVerification, executionPlan: executionPlan, beforeView: beforeView,
            requiredFront: requiredFront, surfacePid: surfacePid, surfaceWindowBefore: surfaceWindowBefore,
            requiredWindow: requiredWindow, requiredIdentity: requiredIdentity, selectsAll: selectsAll,
            selectionTarget: selectionTarget, wheel: wheel))
    }

    private func handGestureEmission(
        _ state: HandGestureState, _ admission: HandGestureAdmission, body: [String: JSONValue], textSignals: MacWaitSignals?,
        turn: Turn, context: MacOperationContext
    ) async -> MacControlResult? {
        let (gesture, executionPlan) = (state.gesture, admission.executionPlan)
        let (requiredFront, requiredWindow, requiredIdentity) = (
            admission.requiredFront, admission.requiredWindow, admission.requiredIdentity)
        let execution = await executeHand(executionPlan, action: "hand", body: body, turn: turn, context: context) { step in
            let posts: Bool = if case .wait = step { false } else { true }
            if let requiredIdentity, posts {
                guard let focused = accessibilityActSource(context: context).focusedWindow(pid: requiredIdentity.pid, context: context),
                      case .matched = MacAXWindowIdentity.match(requiredIdentity, among: [(focused, focused.identity)]) else {
                    return injectionRefusal(action: "hand", error: "front_window_changed", extra: [
                        "requested_events_emitted": .int(Int64(state.emittedEvents)),
                        "effects_may_have_occurred": .bool(state.emittedEvents > 0)])
                }
            }
            if let requiredFront, posts, accessibilitySource(context: context).frontmostApp()?.processIdentifier != requiredFront {
                return injectionRefusal(action: "hand", error: "front_changed", extra: [
                    "requested_events_emitted": .int(Int64(state.emittedEvents)),
                    "effects_may_have_occurred": .bool(state.emittedEvents > 0),
                ])
            }
            if let requiredFront, let requiredWindow, posts,
               let missed = watchedWindowMiss(step, window: requiredWindow, pid: requiredFront, context: context) {
                return injectionRefusal(action: "hand", error: missed, extra: [
                    "requested_events_emitted": .int(Int64(state.emittedEvents)),
                    "effects_may_have_occurred": .bool(state.emittedEvents > 0),
                ])
            }
            if Task.isCancelled { return injectionRefusal(action: "hand", error: "gesture_cancelled") }
            // Recheck immediately before pointer input after every suspension because focus or authority may have changed.
            if let refusal = imageMiss(state, step, context: context) { return refusal }
            switch step {
            case .key(let event):
                if event.unicodeText != nil, !state.checkedTextInput {
                    state.checkedTextInput = true
                    guard let textSignals else { return injectionRefusal(action: "hand", error: "text_observer_unavailable") }
                    guard let pid = requiredFront ?? accessibilitySource(context: context).frontmostApp()?.processIdentifier else {
                        return injectionRefusal(action: "hand", error: "front_unknown")
                    }
                    if gesture == "click_type", state.clickTarget?.pid != pid {
                        return injectionRefusal(action: "hand", error: "front_changed")
                    }
                    let editorBefore = gesture == "click_type" ? state.clickTarget?.element : nil
                    state.textFocus = await waitForTextFocus(
                        pid: pid, target: editorBefore, clickPoint: state.clickTarget?.point, signals: textSignals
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
                if let input = state.textFocus, event.down,
                   let pid = requiredFront ?? accessibilitySource(context: context).frontmostApp()?.processIdentifier,
                   !accessibilityActSource(context: context).isFocusedElement(input, pid: pid, context: context) {
                    return injectionRefusal(action: "hand", error: "focus_moved", extra: [
                        "requested_events_emitted": .int(Int64(state.emittedEvents)),
                    ])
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
        }
        if let refusal = handback(state, execution) { return refusal }
        return nil
    }

    private func handGestureVerdict(
        _ state: HandGestureState, _ admission: HandGestureAdmission, body: [String: JSONValue], dragTravelMs: Int?,
        textSignals: MacWaitSignals?, dragSelectionBefore: (target: MacAXActTarget, selection: NSRange)?, turn: Turn, context: MacOperationContext
    ) async -> MacControlResult {
        let (started, gesture, plan, textInput, checkedTextInput) = (
            state.started, state.gesture, state.plan, state.textInput, state.checkedTextInput)
        let (defersVisualVerification, beforeView, requiredFront, surfacePid, surfaceWindowBefore, selectsAll, selectionTarget) = (
            admission.defersVisualVerification, admission.beforeView, admission.requiredFront, admission.surfacePid,
            admission.surfaceWindowBefore, admission.selectsAll, admission.selectionTarget)
        if let input = textInput, let text = body["text"]?.stringValue, let textSignals,
           let pid = requiredFront ?? accessibilitySource(context: context).frontmostApp()?.processIdentifier {
            _ = await waitForTextInput(
                pid: pid, target: input.target, value: input.inserting(text), changedFrom: input, signals: textSignals
            , context: context)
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
        // Compare complete values; excerpts lack caption/group context and stay redacted.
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
        if verdict.status == "acted_unobserved", let before = dragSelectionBefore,
           let after = accessibilityActSource(context: context).textInput(before.target, context: context)?.selection,
           after != before.selection, after.length > 0 {
            verdict = .init(status: "acted", note: "The dragged-over text is selected: \(after.length) characters (was \(before.selection.length)).")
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
                "text_value_verified": checkedTextInput ? .bool(verdict.status == "acted") : .null,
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

    // Capture evidence inside the same canonical operation. Browser scroll and Page Down often change pixels while the accessibility document remains
    // structurally identical, so the fused image participates in the comparison instead of relying on AX notifications alone.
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

    // Check press and release positions; a drag's intervening path can cross unnamed background the capture never described.
    private func imageMiss(_ state: HandGestureState, _ step: MacHandStep, context: MacOperationContext) -> MacControlResult? {
        guard let imageCapture = state.imageCapture, case .mouse(let event) = step, event.phase == .down || event.phase == .up else { return nil }
        guard let point = MacPointerPosition(x: event.x, y: event.y) else {
            return injectionRefusal(action: "hand", error: MacLookFrameStore.ResolveFailure.staleFrame.rawValue,
                extra: ["requested_events_emitted": .int(Int64(state.emittedEvents)),
                        "effects_may_have_occurred": .bool(state.emittedEvents > 0),
                        "guidance": .string("The image point is not finite; look again with pixels:true.")])
        }
        guard let failure = imageCapture.refusal(at: point, now: now(), context: context) else { return nil }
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
    var clickTarget: (pid: Int32, element: MacAXActTarget?, point: CGPoint)?
    var imageCapture: MacImageCapture?

    init(started: Date, gesture: String, plan: [MacHandStep]) {
        self.started = started
        self.gesture = gesture
        self.plan = plan
    }
}
