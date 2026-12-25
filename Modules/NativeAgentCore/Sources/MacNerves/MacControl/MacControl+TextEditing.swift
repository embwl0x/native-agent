import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import ApplicationServices
import CoreGraphics
import AppKit
import NativeAgentShared
import UserNotifications
import SenseCore
// Blueprint: | `MacControl+TextEditing.swift` | `MacControl.typeText` and its stages `typeTextAppending`, `typeTextContinuing`, `typeTextWithAX`, `typeTextWithKeys`: One writer; event-judged focus and selection acknowledgement; an insertion goes only over the text and selection it read, read once more if they moved and refused if other text is selected by then |

extension MacControl {
    static let selectionMoved = "The text selected there is no longer what I read, so typing would have replaced something else. Nothing was typed. "
        + "Read the editor again and select the passage you mean."
    static let selectionUnreadable = "This editor's text or its selection could not be read, so what typing would replace is not known. Nothing was typed. "
        + "Click where the text goes, then type at the keyboard focus."

    func typeText(
        body: [String: JSONValue], entry: MacLookFrameEntry, framePid: Int32,
        target: MacAXActTarget, handle: String,
        text: String?, typeMode: MacTypeMode, keystrokes: Bool,
        noteActuation: (String) -> Void, recordAXOutcome: (MacAXActOutcome) -> Void, refuseInput: (String) -> MacActPerformed?,
        turn: Turn, context: MacOperationContext, ledgeredSetFocused: (MacAXActTarget) -> MacAXActOutcome) async -> MacActPerformed? {
        func ledgeredSetSelectedText(_ read: MacAXTextInput, text: String) -> MacAXActOutcome {
            let outcome = accessibilityActSource(context: context).setSelectedText(target, text: text, over: read, turn: turn, context: context)
            recordAXOutcome(outcome)
            if outcome.emissionAttempted { noteActuation("AXSelectedText") }
            return outcome
        }
        func ledgeredSetSelectedTextRange(_ actTarget: MacAXActTarget, range: NSRange) -> MacAXActOutcome {
            let outcome = accessibilityActSource(context: context).setSelectedTextRange(actTarget, range: range, turn: turn, context: context)
            recordAXOutcome(outcome)
            if outcome.emissionAttempted { noteActuation("AXSelectedTextRange") }
            return outcome
        }

        guard let text, !text.isEmpty || context.textRestore != nil else { return nil }
        guard MacActClosedLoop.canType(role: target.role) else { return nil }
        if let refusal = MacActClosedLoop.secureFieldRefusal(role: target.role) {
            return MacActPerformed(
                ok: false,
                method: "none",
                requestedAction: "type",
                error: refusal.reason,
                target: target,
                actedHandle: handle,
                extra: [
                    "posted_events": .int(0),
                    "guidance": .string(refusal.note),
                ]
            )
        }
        let textSignals = MacWaitSignals(effects: effectObserverSource, activation: defaultMacAppActivationObserverSource(), pid: framePid)
        defer { textSignals.stop() }
        if typeMode == .append {
            return await typeTextAppending(text, signals: textSignals, body: body, framePid: framePid,
                target: target, handle: handle, keystrokes: keystrokes, noteActuation: noteActuation,
                refuseInput: refuseInput, turn: turn, context: context, ledgeredSetFocused: ledgeredSetFocused,
                ledgeredSetSelectedText: ledgeredSetSelectedText, ledgeredSetSelectedTextRange: ledgeredSetSelectedTextRange)
        }
        if let continuation = turn.macContinuation, continuation.isPending {
            return await typeTextContinuing(text, continuation: continuation, body: body, entry: entry, framePid: framePid,
                target: target, handle: handle, keystrokes: keystrokes,
                noteActuation: noteActuation, refuseInput: refuseInput, turn: turn, context: context,
                ledgeredSetSelectedText: ledgeredSetSelectedText)
        }
        let beforeValueWrite = accessibilityActSource(context: context).reread(target, context: context)?.value
        if body["after"]?.objectValue?["expect"] == .string("text") {
            guard let beforeValueWrite,
                  target.value?.utf8.elementsEqual(beforeValueWrite.utf8) == true,
                  context.textRestore.map({ beforeValueWrite.utf8.elementsEqual($0.written.utf8) }) != false else {
                return MacActPerformed(ok: false, method: "none", requestedAction: "type",
                    error: "reversible_text_baseline_unavailable", target: target, actedHandle: handle,
                    extra: ["effects": .string("none")])
            }
        }
        if !keystrokes {
            var valueWrite = typeTextWithAX(text, target: target, handle: handle, turn: turn, context: context,
                ledgeredSetSelectedText: ledgeredSetSelectedText,
                noteActuation: noteActuation, recordAXOutcome: recordAXOutcome)
            valueWrite.textBeforeWrite = beforeValueWrite
            return valueWrite
        }
        return await typeTextWithKeys(text, textSignals: textSignals, body: body, framePid: framePid, target: target,
            handle: handle, noteActuation: noteActuation, refuseInput: refuseInput, turn: turn, context: context,
            ledgeredSetFocused: ledgeredSetFocused)
    }

    private func typeTextAppending(
        _ text: String, signals: MacWaitSignals, body: [String: JSONValue], framePid: Int32,
        target: MacAXActTarget, handle: String, keystrokes: Bool,
        noteActuation: (String) -> Void, refuseInput: (String) -> MacActPerformed?, turn: Turn, context: MacOperationContext,
        ledgeredSetFocused: (MacAXActTarget) -> MacAXActOutcome,
        ledgeredSetSelectedText: (MacAXTextInput, String) -> MacAXActOutcome,
        ledgeredSetSelectedTextRange: (MacAXActTarget, NSRange) -> MacAXActOutcome) async -> MacActPerformed {
        var method = "none"
        var posted = 0
        var expected: String?
        func result(_ error: String? = nil) -> MacActPerformed {
            MacActPerformed(
                ok: error == nil, method: method, requestedAction: "type",
                error: error, target: target,
                actedHandle: handle,
                extra: [
                    "mode": .string("append"),
                    "posted_events": .int(Int64(posted)),
                    "guidance": .string(error.map {
                        """
                            Append stopped: \($0). The whole value was not replaced. Inspect the target before retrying; insertion may be partial if \
                            input was delivered.
                            """
                    } ?? "Append input was delivered."),
                ], expectedText: expected
            )
        }
        guard let before = accessibilityActSource(context: context).textInput(target, context: context) else {
            return result("append_text_or_selection_unreadable")
        }
        let end = NSRange(location: before.value.utf16.count, length: 0)
        expected = before.value + text
        func waitForValue(_ value: String, selection: NSRange? = nil) async -> Bool {
            let end = await macSettle("append_selection", signals: signals, patience: 0.75) {
                guard !Task.isCancelled else { return false }
                if let input = accessibilityActSource(context: context).textInput(target, context: context), input.value == value,
                   selection == nil || input.selection == selection { return true }
                return false
            }
            return end.isHeld
        }
        func atUnchangedEnd() -> Bool {
            guard let input = accessibilityActSource(context: context).textInput(target, context: context) else { return false }
            return input.value == before.value && input.selection == end
        }
        guard !Task.isCancelled else { return result("cancelled") }
        let positioned = ledgeredSetSelectedTextRange(target, end)
        switch positioned.status {
        case .performed, .unanswered:
            guard await waitForValue(before.value, selection: end) else {
                return result("append_end_not_verified")
            }
            if !keystrokes {
                guard !Task.isCancelled else { return result("cancelled") }
                method = "ax_selected_text"
                switch ledgeredSetSelectedText(MacAXTextInput(target: before.target, value: before.value, selection: end), text).status {
                case .performed, .unanswered:
                    return result()
                case .moved:
                    method = "none"
                    return result("append_target_changed")
                case .unsupported:
                    return result("append_insertion_unsupported")
                case .invalidTarget, .failed, .unverified:
                    return result("append_insertion_outcome_unknown")
                }
            }
        case .unsupported:
            guard keystrokes else { return result("append_end_position_unsupported") }
        case .unverified:
            return result("append_end_not_verified")
        case .invalidTarget, .failed, .moved:
            return result("append_end_position_failed")
        }
        guard accessibilityActSource(context: context).textInput(target, context: context)?.value == before.value else {
            return result("append_target_changed")
        }
        guard eventSink.isAvailable, !secureEntry(context: context) else {
            return result("append_keyboard_unavailable")
        }
        if let refusal = refuseInput("type") { return result(refusal.error ?? "append_window_not_key") }
        _ = ledgeredSetFocused(target)
        func focusHolds() -> Bool {
            !Task.isCancelled && actingPID(context: context) == framePid
                && accessibilityActSource(context: context).isFocusedElement(target, pid: framePid, context: context)
        }
        guard focusHolds() else { return result("append_target_not_focused") }
        method = "keystroke_injection"
        noteActuation("cmd+down")
        let positionedByKeys = await executeHand(MacHandRepertoire.chord(
            MacKeyChord(modifiers: .command, keyCode: 0x7D, source: "cmd+down")), action: "act", body: body, turn: turn, context: context) { step in
            step.keyEvent?.down == true && !focusHolds()
                ? self.injectionRefusal(action: "act", error: "append_focus_moved") : nil
        }
        posted += positionedByKeys.emitted
        if let refusal = positionedByKeys.refusal { return result(refusal.error) }
        guard await waitForValue(before.value, selection: end), focusHolds(), atUnchangedEnd() else {
            return result("append_end_not_verified")
        }
        noteActuation("type")
        let passage = MacTypedPassage(before, at: end)
        let typed = await executeHand(MacHandRepertoire.type(text: text), action: "act", body: body, turn: turn, context: context) { step in
            guard step.keyEvent?.down == true else { return nil }
            guard focusHolds() else { return self.injectionRefusal(action: "act", error: "append_focus_moved") }
            return self.holdsPassage(passage, in: target, context: context) ? nil
                : self.injectionRefusal(action: "act", error: "append_selection_moved")
        }
        posted += typed.emitted
        return result(typed.refusal?.error)
    }

    private func typeTextWithAX(
        _ text: String, target: MacAXActTarget, handle: String, turn: Turn, context: MacOperationContext,
        ledgeredSetSelectedText: (MacAXTextInput, String) -> MacAXActOutcome,
        noteActuation: (String) -> Void, recordAXOutcome: (MacAXActOutcome) -> Void
    ) -> MacActPerformed {
        func refused(_ error: String, _ guidance: String) -> MacActPerformed {
            MacActPerformed(ok: false, method: "none", requestedAction: "type", error: error, target: target,
                actedHandle: handle,
                extra: ["posted_events": .int(0), "effects": .string("none"), "guidance": .string(guidance)])
        }
        if !MacActClosedLoop.replacesTextValue(role: target.role) {
            guard var read = accessibilityActSource(context: context).textInput(target, context: context) else {
                return refused("text_selection_unreadable", Self.selectionUnreadable)
            }
            var outcome = ledgeredSetSelectedText(read, text)
            if outcome.status == .moved {
                guard let again = accessibilityActSource(context: context).textInput(target, context: context) else {
                    return refused("text_selection_unreadable", Self.selectionUnreadable)
                }
                guard again.editsWhatWasRead(read) else { return refused("text_selection_moved", Self.selectionMoved) }
                read = again
                outcome = ledgeredSetSelectedText(read, text)
                if outcome.status == .moved { return refused("text_selection_moved", Self.selectionMoved) }
            }
            return MacActPerformed(
                ok: outcome.isSent, method: "ax_selected_text", requestedAction: "type",
                error: outcome.isSent ? nil : "ax_selected_text_\(outcome.rawValue)",
                target: target, actedHandle: handle,
                expectedText: read.inserting(text)
            )
        }
        let result = MacAccessibilityActuator.act(source: accessibilityActSource(context: context), target: target,
            action: nil, value: text, turn: turn, context: context)
        recordAXOutcome(result.outcome)
        if result.outcome.emissionAttempted { noteActuation(result.requestedAction) }
        return summarize(result, target: target, actedHandle: handle, text: text)
    }

    private func typeTextContinuing(
        _ text: String, continuation: MacWorkContinuation, body: [String: JSONValue], entry: MacLookFrameEntry, framePid: Int32,
        target: MacAXActTarget, handle: String, keystrokes: Bool,
        noteActuation: (String) -> Void, refuseInput: (String) -> MacActPerformed?, turn: Turn, context: MacOperationContext,
        ledgeredSetSelectedText: (MacAXTextInput, String) -> MacAXActOutcome) async -> MacActPerformed {
        var typingMethod = "ax_selected_text"
        var expected: String?
        let inputStartCount = context.driver?.inputCount ?? 0
        func continuationResult(_ error: String?, delivered: Bool = false) -> MacActPerformed {
            let posted = (context.driver?.inputCount ?? inputStartCount) - inputStartCount
            return MacActPerformed(ok: error == nil, method: delivered || posted > 0 ? typingMethod : "none",
                requestedAction: "type", error: error, target: target,
                actedHandle: handle,
                extra: ["ax_delivered": .bool(delivered),
                        "posted_events": .int(Int64(posted))], expectedText: expected)
        }
        guard continuation.app?.processIdentifier == framePid,
              continuation.focusPath == entry.path,
              let before = accessibilityActSource(context: context).textInput(target, context: context),
              before.selection == continuation.selectionRange,
              continuation.refusal(context: context) == nil else {
            return continuationResult("stale_continuation_target")
        }
        expected = before.inserting(text)
        guard !Task.isCancelled else { return continuationResult("cancelled") }
        if keystrokes {
            typingMethod = "keystroke_injection"
            guard eventSink.isAvailable else { return continuationResult("event_injection_unavailable") }
            if let refusal = MacActClosedLoop.secureInputRefusal(active: secureEntry(context: context)) {
                return continuationResult(refusal.reason)
            }
            if let refusal = refuseInput("type") {
                return continuationResult(refusal.error ?? "focus_moved")
            }
            let passage = MacTypedPassage(before)
            let execution = await executeHand(MacHandRepertoire.type(text: text), action: "act", body: body, turn: turn,
                context: context) { step in
                guard let event = step.keyEvent else { return nil }
                if event.down {
                    guard !Task.isCancelled,
                          context.driver?.allowsInput(context: context) == true,
                          accessibilityActSource(context: context).isFocusedElement(target, pid: framePid, context: context) else {
                        return self.injectionRefusal(action: "act", error: "focus_moved")
                    }
                    if continuation.isPending {
                        guard continuation.refusal(context: context) == nil,
                              let current = accessibilityActSource(context: context).textInput(target, context: context),
                              current.value == before.value, current.selection == before.selection else {
                            return self.injectionRefusal(action: "act", error: "stale_continuation_target")
                        }
                    } else if !self.holdsPassage(passage, in: target, context: context) {
                        return self.injectionRefusal(action: "act", error: "text_selection_moved")
                    }
                    if let refusal = refuseInput("type") {
                        return self.injectionRefusal(action: "act", error: refusal.error ?? "focus_moved")
                    }
                }
                return nil
            }
            if execution.emitted > 0 { noteActuation("type") }
            return continuationResult(execution.refusal?.error)
        }
        let outcome = ledgeredSetSelectedText(before, text)
        switch outcome.status {
        case .performed, .unanswered:
            return continuationResult(nil, delivered: true)
        case .unsupported:
            return continuationResult("selection_insertion_unsupported")
        case .invalidTarget, .moved:
            return continuationResult("stale_continuation_target")
        case .failed, .unverified:
            return continuationResult("continuation_insertion_outcome_unknown")
        }
    }

    private func typeTextWithKeys(
        _ text: String, textSignals: MacWaitSignals, body: [String: JSONValue], framePid: Int32, target: MacAXActTarget,
        handle: String, noteActuation: (String) -> Void, refuseInput: (String) -> MacActPerformed?, turn: Turn,
        context: MacOperationContext, ledgeredSetFocused: (MacAXActTarget) -> MacAXActOutcome) async -> MacActPerformed {
        let focusOutcome = ledgeredSetFocused(target)
        let focusMethod = focusOutcome.isSent ? "ax_focus" : "none"
        guard focusOutcome.isSent else {
            return MacActPerformed(
                ok: false,
                method: "none",
                requestedAction: "type",
                error: "focus_not_settable",
                target: target,
                actedHandle: handle,
                extra: ["focus_method": .string(focusMethod)]
            )
        }
        guard eventSink.isAvailable else {
            return MacActPerformed(
                ok: false,
                method: "none",
                requestedAction: "type",
                error: "event_injection_unavailable",
                target: target,
                actedHandle: handle,
                extra: ["focus_method": .string(focusMethod)]
            )
        }
        if let refusal = MacActClosedLoop.secureInputRefusal(
            active: secureEntry(context: context)
        ) {
            return MacActPerformed(
                ok: false,
                method: "none",
                requestedAction: "type",
                error: refusal.reason,
                target: target,
                actedHandle: handle,
                extra: [
                    "posted_events": .int(0),
                    "focus_method": .string(focusMethod),
                    "guidance": .string(refusal.note),
                ]
            )
        }
        func holdsFocus() async -> Bool {
            let end = await macSettle("text_exact_focus", signals: textSignals, patience: 0.3) {
                !Task.isCancelled && accessibilityActSource(context: context).isFocusedElement(target, pid: framePid, context: context)
            }
            return end.isHeld
        }
        guard await holdsFocus() else {
            return MacActPerformed(ok: false, method: "ax_focus", requestedAction: "type",
                error: "target_not_focused", target: target,
                actedHandle: handle,
                extra: ["posted_events": .int(0), "focus_method": .string(focusMethod),
                    "guidance": .string("""
                        Accessibility focus was accepted but this field has not acquired keyboard focus yet. Read the app before typing; no keys were \
                        posted.
                        """)])
        }
        if let refusal = refuseInput("type") { return refusal }
        func typingFailure(_ error: String) -> MacActPerformed {
            MacActPerformed(
                ok: false, method: "keystroke_injection", requestedAction: "type",
                error: error, target: target,
                actedHandle: handle,
                extra: ["focus_method": .string(focusMethod)]
            )
        }
        guard let focused = await waitForTextFocus(pid: framePid, target: target, clickPoint: nil, signals: textSignals, context: context) else {
            var pending = typingFailure("text_editor_not_ready")
            pending.extra["guidance"] = .string("The editor has not acquired text focus yet. No text was typed; inspect the app before continuing.")
            return pending
        }
        var input = accessibilityActSource(context: context).textInput(focused, context: context)
        if let refusal = refuseInput("type") { return refusal }
        let replacesField = MacActClosedLoop.replacesTextValue(role: target.role)
        if replacesField {
            guard let input else { return typingFailure("text_selection_not_ready") }
            if input.selection != NSRange(location: 0, length: input.value.utf16.count) {
                noteActuation("select_all")
                let emission = await executeHand(MacHandRepertoire.chord(MacKeyChord(modifiers: .command, keyCode: 0x00, source: "cmd+a")), action: "act",
                    body: body, named: "Select All", turn: turn, context: context) { step in
                    guard step.keyEvent?.down == true else { return nil }
                    guard refuseInput("type") == nil,
                          accessibilityActSource(context: context).isFocusedElement(focused, pid: framePid, context: context) else {
                        return self.injectionRefusal(action: "act", error: "focus_moved")
                    }
                    return nil
                }
                if let refusal = emission.refusal { return typingFailure(refusal.error ?? "text_selection_not_ready") }
                guard await waitForTextInput(pid: framePid, target: input.target, selectedAll: true,
                                            signals: textSignals, context: context) != nil else {
                    var pending = typingFailure("text_selection_not_ready")
                    pending.extra["guidance"] = .string("Select-all input was delivered; its selection is not verified yet. No replacement text was typed.")
                    return pending
                }
            }
        }
        if let refusal = refuseInput("type") { return refusal }
        var typingRefusal: MacActPerformed?
        var passage: MacTypedPassage?
        var sent = 0
        func stopped(_ error: String, _ guidance: String, after sent: Int) -> MacActPerformed {
            var refused = typingFailure(error)
            refused.extra["guidance"] = .string(sent == 0 ? guidance
                : "The caret left the text being typed after \(sent) of \(text.count) characters had gone out; the rest were not sent. "
                    + "Read the field before typing again.")
            refused.extra["effects"] = .string(sent == 0 ? "none" : "unknown")
            refused.extra["effects_may_have_occurred"] = .bool(sent > 0)
            return refused
        }
        let execution = await executeHand(MacHandRepertoire.type(text: text), action: "act", body: body, turn: turn, context: context) { step in
            guard let event = step.keyEvent else { return nil }
            if event.down {
                guard !Task.isCancelled,
                      accessibilityActSource(context: context).isFocusedElement(focused, pid: framePid, context: context) else {
                    return self.injectionRefusal(action: "act", error: "focus_moved")
                }
                if let refusal = refuseInput("type") {
                    typingRefusal = refusal
                    return self.injectionRefusal(action: "act", error: refusal.error ?? "focus_moved")
                }
                var lost: (error: String, guidance: String)?
                if let passage {
                    if !self.holdsPassage(passage, in: focused, context: context) { lost = ("text_selection_moved", Self.selectionMoved) }
                } else if !replacesField {
                    if let read = input, let now = accessibilityActSource(context: context).textInput(focused, context: context) {
                        if now.editsWhatWasRead(read) {
                            input = now
                            passage = MacTypedPassage(now)
                        } else { lost = ("text_selection_moved", Self.selectionMoved) }
                    } else { lost = ("text_selection_unreadable", Self.selectionUnreadable) }
                }
                if let lost {
                    typingRefusal = stopped(lost.error, lost.guidance, after: sent)
                    return self.injectionRefusal(action: "act", error: lost.error)
                }
                sent += event.unicodeText?.count ?? 1
            }
            return nil
        }
        if let typingRefusal { return typingRefusal }
        if let refusal = execution.refusal { return typingFailure(refusal.error ?? "focus_moved") }
        let expectedValue = replacesField ? text : input?.inserting(text)
        return MacActPerformed(
            ok: true,
            method: "keystroke_injection",
            requestedAction: "type",
            error: nil,
            target: target,
            actedHandle: handle,
            extra: [
                "focus_method": .string(focusMethod),
                "text_character_count": .int(Int64(text.count)),
            ], expectedText: expectedValue
        )
    }
}
