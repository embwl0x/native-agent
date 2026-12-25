import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import CoreGraphics
// Blueprint: | `MacControl+DirectInput.swift` | `MacControl`: `handleKeystroke`, `handleClick` |

extension MacControl {
    private enum MarkResolution {
        case absent
        case resolved(MacScreenViewMark, MacScreenViewSnapshot)
        case refused(MacControlResult)
    }

    private func resolveMarkReference(
        action: String,
        body: [String: JSONValue]
    ) async -> MarkResolution {
        guard let mark = body["mark"]?.integerValue.flatMap(Int.init(exactly:)) else { return .absent }
        guard let viewId = body["view"]?.stringValue,
              !viewId.isEmpty else {
            return .refused(injectionRefusal(
                action: action,
                error: "missing required field: view (set by mac.act from its own look; not an agent argument)",
                status: 400,
                extra: ["mark": .int(Int64(mark))]
            ))
        }
        switch await screenViewStore.resolve(viewId: viewId, mark: mark, now: now()) {
        case .success(let hit):
            guard let snapshot = await screenViewStore.snapshot(viewId: viewId) else {
                return .refused(injectionRefusal(action: action, error: "stale_view", status: 409))
            }
            return .resolved(hit, snapshot)
        case .failure(let failure):
            return .refused(injectionRefusal(
                action: action,
                error: "\(failure.rawValue): \(failure.guidance)",
                status: 409,
                extra: [
                    "mark": .int(Int64(mark)),
                    "view": .string(viewId),
                    "mark_resolution": .string(failure.rawValue),
                ]
            ))
        }
    }

    private func liveMarkedTarget(
        _ mark: MacScreenViewMark,
        snapshot: MacScreenViewSnapshot,
        context: MacOperationContext
    ) throws -> MacAXActTarget? {
        guard let identity = snapshot.windowIdentity,
              !PersonOnlyWindows.isOwnProcess(identity.pid),
              actingPID(context: context) == identity.pid,
              let label = mark.label, !label.isEmpty,
              ["title", "value", "descendant_text"].contains(mark.labelSource)
        else { return nil }
        let windows = try accessibilityActSource(context: context).windows(pid: identity.pid, context: context)
        guard case .matched(let window, _) = MacAXWindowIdentity.match(
            identity, among: windows.map { (handle: $0, identity: $0.identity) }
        ), let focused = accessibilityActSource(context: context).focusedWindow(pid: identity.pid, context: context),
           focused.handle == window.handle,
           let target = try accessibilityActSource(context: context).uniqueTarget(
               role: mark.role, label: label, labelSource: mark.labelSource, inWindow: window
           , context: context), target.enabled == true
        else { return nil }
        return target
    }

    func handleKeystroke(_ body: [String: JSONValue], turn: Turn, context: MacOperationContext) async throws -> MacControlResult {
        let started = now()
        let rawText = body["text"]?.stringValue
        let rawKeys = body["keys"]?.stringValue
        if (rawText?.isEmpty ?? true) && (rawKeys?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) {
            return injectionRefusal(
                action: "keystroke",
                error: "missing required field: text|keys",
                status: 400
            )
        }
        var text: String?
        var chords: [MacKeyChord] = []
        do {
            if let rawText, !rawText.isEmpty {
                text = try MacKeySyntax.validateText(rawText)
            }
            if let rawKeys, !rawKeys.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                chords = try MacKeySyntax.parseChords(rawKeys)
            }
        } catch {
            let message = (error as? MacKeySyntaxError)?.errorDescription ?? "\(error)"
            return injectionRefusal(action: "keystroke", error: message, status: 400)
        }
        let reply = try await MacActSerial.shared.holding(context: context) { [text, chords] context async throws -> MacControlResult in
            try await self.postKeystroke(text, chords: chords, body: body, started: started, turn: turn, context: context)
        }
        return reply ?? keystrokeStopped(context: context)
    }

    private func keystrokeStopped(context: MacOperationContext) -> MacControlResult {
        let expired = context.expired
        let status = expired ? "timed_out" : "cancelled"
        return injectionRefusal(action: "keystroke", error: status, status: expired ? 408 : nil,
            extra: ["status": .string(status), "timed_out": .bool(expired), "effects": .string("none"), "key_events": .int(0)])
    }

    private func postKeystroke(
        _ text: String?, chords: [MacKeyChord], body: [String: JSONValue], started: Date, turn: Turn, context: MacOperationContext
    ) async throws -> MacControlResult {
        if case .refuse(let refusal) = try await gatePreflightOutcome(action: "keystroke", body: body, turn: turn, context: context) {
            return refusal
        }
        if let refusal = await attentionActionRefusal(action: "keystroke", body: body, turn: turn, context: context) {
            return refusal
        }
        if let refusal = injectionPreconditions(action: "keystroke", requiresSink: true, context: context) {
            return refusal
        }
        guard !Task.isCancelled, !context.expired else { return keystrokeStopped(context: context) }
        await MacActSerial.shared.ownInputs(context.driver)
        guard let text else { return await sendKeystroke(nil, chords: chords, body: body, started: started, turn: turn, context: context) }
        let typed: MacControlResult
        if context.seat == nil, let pid = actingPID(context: context), !PersonOnlyWindows.isOwnProcess(pid) {
            typed = await seated(on: pid, named: false, action: "keystroke", turn: turn, context: context) {
                await sendKeystroke(text, chords: [], body: body, started: started, turn: turn, context: $0)
            }
        } else {
            typed = await sendKeystroke(text, chords: [], body: body, started: started, turn: turn, context: context)
        }
        guard typed.ok, !chords.isEmpty else { return typed }
        let pressed = await sendKeystroke(nil, chords: chords, body: body, started: started, turn: turn, context: context)
        let sent = typed.output.objectValue ?? [:]
        let keys = (sent["key_events"]?.integerValue ?? 0) + (pressed.output.objectValue?["key_events"]?.integerValue ?? 0)
        return pressed.recording(["text_characters": sent["text_characters"] ?? .null, "key_events": .int(keys)]
            .merging(pressed.ok ? [:] : ["effects": .string("unknown")]) { _, new in new })
    }

    private func sendKeystroke(
        _ text: String?, chords: [MacKeyChord], body: [String: JSONValue], started: Date, turn: Turn, context: MacOperationContext
    ) async -> MacControlResult {
        let plan = text.map { MacHandRepertoire.type(text: $0) } ?? []
        let held = await MacBodyNerve.holding(pid: actingPID(context: context), turn: turn, context: context, expect: .hidInput) {
            await context.keyed {
                await executeHand(plan + chords.flatMap(MacHandRepertoire.chord), action: "keystroke", body: body, turn: turn, context: context)
            }
        }
        let execution = held.value
        await screenViewStore.invalidate()
        if let refusal = execution.refusal {
            var output = refusal.output.objectValue ?? [:]
            output["key_events"] = .int(Int64(execution.emitted))
            output["recovery_events_emitted"] = .int(Int64(execution.recovery))
            return MacControlResult(ok: false, action: refusal.action, output: .object(output), error: refusal.error,
                durationMs: refusal.durationMs, httpStatus: refusal.httpStatus, operationId: refusal.operationId,
                operationState: refusal.operationState, verification: refusal.verification, nativePage: refusal.nativePage).recording(held.receipt)
        }
        return MacControlResult(
            ok: true,
            action: "keystroke",
            output: .object([
                "ok": .bool(true),
                "status": .string("typed"),
                "text_characters": .int(Int64(text?.count ?? 0)),
                "chords": .array(chords.map { $0.toJSON() }),
                "key_events": .int(Int64(execution.emitted)),
                "verified": .bool(false),
            ]),
            error: nil,
            durationMs: Int(now().timeIntervalSince(started) * 1000)
        ).recording(held.receipt)
    }

    func handleClick(_ body: [String: JSONValue], turn: Turn, context: MacOperationContext) async -> MacControlResult {
        let started = now()
        switch planClick(body) {
        case .refused(let refusal): return refusal
        case .ready(let plan, let button, let describe):
            let chrome = plan.contains { step in
                step.pointerEvent.map { SystemMacVisualObstructionProbe.onSystemChrome(x: $0.x, y: $0.y) } == true
            }
            if context.seat == nil, !chrome, let pid = handTargetPID(plan, context: context), !PersonOnlyWindows.isOwnProcess(pid) {
                return await seated(on: pid, named: false, action: "click", turn: turn, context: context) { await handleClick(body, turn: turn, context: $0) }
            }
            let pid = handTargetPID(plan, context: context)
            let held = await MacBodyNerve.holding(nil, pid: pid, turn: turn, context: context, expect: .hidInput) {
                await executeClick(plan, button: button, description: describe, body: body,
                    started: started, turn: turn, context: context)
            }
            return held.value.recording(held.receipt)
        }
    }

    private enum ClickPlan {
        case refused(MacControlResult)
        case ready([MacHandStep], MacMouseButton, [String: JSONValue])
    }

    private func planClick(_ body: [String: JSONValue]) -> ClickPlan {
        let button: MacMouseButton
        if let supplied = body["button"] {
            guard let raw = supplied.stringValue?.lowercased(), let parsed = MacMouseButton(rawValue: raw) else {
                return .refused(injectionRefusal(action: "click", error: "button must be left or right", status: 400))
            }
            button = parsed
        } else { button = body["right"] == .bool(true) ? .right : .left }
        if let right = body["right"], right != .bool(true), right != .bool(false) {
            return .refused(injectionRefusal(action: "click", error: "right must be a boolean", status: 400))
        }
        let durationMs: Int
        if let supplied = body["duration_ms"] {
            guard let ms = supplied.integerValue.flatMap(Int.init(exactly:)), (80...2_000).contains(ms) else {
                return .refused(injectionRefusal(action: "click", error: "duration_ms must be an integer in 80...2000", status: 400))
            }
            durationMs = ms
        } else { durationMs = 240 }

        func point(_ key: String) -> (Double, Double)? {
            if case .object(let obj)? = body[key],
               let x = obj["x"]?.numberValue(coercingStrings: false, finiteOnly: true), let y = obj["y"]?.numberValue(coercingStrings: false,
                   finiteOnly: true) {
                return (x, y)
            }
            if let x = body["\(key)_x"]?.numberValue(coercingStrings: false, finiteOnly: true), let y = body["\(key)_y"]?.numberValue(coercingStrings: false,
                finiteOnly: true) {
                return (x, y)
            }
            return nil
        }

        let plan: [MacHandStep]
        let describe: [String: JSONValue]
        if let from = point("from"), let to = point("to") {
            let steps = max(4, min(60, durationMs / 16))
            let start = CGPoint(x: from.0, y: from.1)
            let end = CGPoint(x: to.0, y: to.1)
            let delay = UInt64(durationMs) * 1_000_000 / UInt64(steps)
            do {
                let drag = try MacHandRepertoire.drag(button: button, from: start, to: end, steps: steps)
                plan = MacHandRepertoire.move(to: start, button: button) + drag.flatMap { step in
                    if case .mouse(let event) = step, event.phase == .down || event.phase == .drag {
                        return [step, .wait(.nanoseconds(delay))]
                    }
                    return [step]
                }
            } catch {
                return .refused(injectionRefusal(action: "click", error: "invalid drag: \(error)", status: 400))
            }
            describe = [
                "gesture": .string("drag"),
                "from": .object(["x": .double(from.0), "y": .double(from.1)]),
                "to": .object(["x": .double(to.0), "y": .double(to.1)]),
                "duration_ms": .int(Int64(durationMs)),
                "drag_steps": .int(Int64(steps)),
            ]
        } else {
            guard let x = body["x"]?.numberValue(coercingStrings: false, finiteOnly: true), let y = body["y"]?.numberValue(coercingStrings: false,
                finiteOnly: true) else {
                return .refused(injectionRefusal(
                    action: "click",
                    error: "missing required field: x,y (or from/to for a drag)",
                    status: 400
                ))
            }
            var count = body["count"]?.integerValue.flatMap(Int.init(exactly:)) ?? 1
            if case .bool(true)? = body["double"] { count = max(count, 2) }
            count = max(1, min(count, 3))
            plan = MacHandRepertoire.click(button: button, at: CGPoint(x: x, y: y), count: count)
            describe = [
                "gesture": .string("click"),
                "x": .double(x),
                "y": .double(y),
                "count": .int(Int64(count)),
            ]
        }
        return .ready(plan, button, describe)
    }

    private func executeClick(
        _ plan: [MacHandStep], button: MacMouseButton, description: [String: JSONValue], body: [String: JSONValue],
        started: Date, turn: Turn, context: MacOperationContext
    ) async -> MacControlResult {
        if let refusal = injectionPreconditions(action: "click", requiresSink: true, context: context) {
            return refusal
        }
        let execution = await executeHand(plan, action: "click", body: body, turn: turn, context: context)
        await screenViewStore.invalidate()
        if let refusal = execution.refusal { return refusal }

        var describe = description
        describe["ok"] = .bool(true)
        describe["status"] = .string("clicked")
        describe["button"] = .string(button.rawValue)
        describe["mouse_events"] = .int(Int64(execution.emitted))
        describe["verified"] = .bool(false)
        return MacControlResult(
            ok: true,
            action: "click",
            output: .object(describe),
            error: nil,
            durationMs: Int(now().timeIntervalSince(started) * 1000)
        )
    }

    func handleAXAct(_ body: [String: JSONValue], turn: Turn, context: MacOperationContext) async -> MacControlResult {
        let started = now()
        if let docked = body["dock"].flatMap(MacImageCapture.Docked.init), let action = body["action"]?.stringValue {
            if let refusal = injectionPreconditions(action: "ax_act", requiresSink: false, context: context) { return refusal }
            if let refusal = await attentionActionRefusal(action: "ax_act", body: body, turn: turn, context: context) { return refusal }
            return await handleDocked(docked, action: action, turn: turn, context: context)
        }
        let mark: MacScreenViewMark, snapshot: MacScreenViewSnapshot
        switch await resolveMarkReference(action: "ax_act", body: body) {
        case .refused(let refusal): return refusal
        case .resolved(let hit, let view):
            mark = hit
            snapshot = view
        case .absent:
            return injectionRefusal(
                action: "ax_act",
                error: "missing required field: mark+view, or dock (set by mac.act; not an agent argument)",
                status: 400
            )
        }
        let path = mark.path
        if path.count > MacAXLimits.hardMaxDepth {
            return injectionRefusal(
                action: "ax_act",
                error: "path deeper than the reader's depth cap (\(MacAXLimits.hardMaxDepth))",
                status: 400
            )
        }
        if let refusal = injectionPreconditions(action: "ax_act", requiresSink: false, context: context) {
            return refusal
        }
        if let refusal = await attentionActionRefusal(action: "ax_act", body: body, turn: turn, context: context) {
            return refusal
        }
        if PersonOnlyWindows.isOwnProcess(actingPID(context: context)) {
            return injectionRefusal(
                action: "ax_act",
                error: Self.selfInspectionError,
                status: 409,
                extra: ["guidance": .string(Self.selfInspectionNote)]
            )
        }

        let requestedAction = body["action"]?.stringValue
        let value = body["value"]?.stringValue
        let live: MacAXActTarget?
        do { live = try liveMarkedTarget(mark, snapshot: snapshot, context: context) }
        catch { return injectionRefusal(action: "ax_act", error: "ax_evidence_unavailable", status: 409,
            extra: ["guidance": .string(error.localizedDescription)]) }
        guard let target = live else {
            return injectionRefusal(action: "ax_act", error: "mark_drifted: take a fresh view", status: 409,
                extra: ["effects": .string("none")])
        }
        let pathJSON = JSONValue.array(path.map { .int(Int64($0)) })
        let held = await MacBodyNerve.holding(snapshot.windowIdentity, turn: turn, context: context, expect: .elementOrSurface) {
            let source = accessibilityActSource(context: context)
            let result = MacAccessibilityActuator.act(source: source, target: target,
                action: requestedAction, value: value, turn: turn, context: context)
            return (result, source.reread(target, context: context))
        }
        let (result, postState) = held.value
        await screenViewStore.invalidate()
        if result.ok, requestedAction == "AXPress" || value != nil {
            context.sentInput?.record(value == nil ? "click" : "type", at: "mark \(mark.mark)", text: value, label: mark.label,
                secret: mark.secret || mark.valueRedaction != nil || mark.labelRedaction != nil, caption: mark.caption)
        }
        let redactValue = (value?.isEmpty == false) || mark.secret
            || mark.valueRedaction != nil
            || (mark.labelSource == "value" && mark.labelRedaction != nil)
        func elementReceipt(_ target: MacAXActTarget, postState: Bool = false) -> JSONValue {
            guard case .object(var object) = target.toJSON(redactingValue: redactValue || postState) else {
                return .null
            }
            if let title = target.title {
                if postState {
                    object["title"] = MacInjectionResultRedaction.redactedSecret(title)
                } else if let redaction = mark.labelRedaction {
                    object["title"] = title == mark.label
                        ? redaction : MacInjectionResultRedaction.redactedSecret(title)
                }
            }
            if !postState, target.value == mark.value,
               let redaction = mark.valueRedaction {
                object["value"] = redaction
            }
            return MacScreenViewTextRedaction.redactedElementJSON(
                .object(object),
                under: mark.label,
                caption: mark.caption
            )
        }
        var output: [String: JSONValue] = [
            "ok": .bool(result.ok),
            "status": .string(result.ok ? "acted" : "failed"),
            "method": .string(result.method),
            "requested_action": .string(result.requestedAction),
            "outcome": .string(result.outcome.rawValue),
            "path": pathJSON,
            "element": elementReceipt(target),
            "post_state": postState.map {
                elementReceipt($0, postState: true)
            } ?? .null,
            "verified": .bool(false),
            "value_redacted": .bool(redactValue),
        ]
        output.merge(held.receipt) { _, new in new }
        output.merge(result.outcome.receipt) { _, new in new }
        output["targeted_by"] = .string("mark")
        output["mark"] = .int(Int64(mark.mark))
        if let error = result.error { output["error"] = .string(error) }
        return MacControlResult(
            ok: result.ok,
            action: "ax_act",
            output: .object(output),
            error: result.error,
            durationMs: Int(now().timeIntervalSince(started) * 1000)
        )
    }

}
