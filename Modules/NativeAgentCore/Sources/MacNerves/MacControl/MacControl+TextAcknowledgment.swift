import Foundation
import CoreGraphics
import NativeAgentCore
// Blueprint: | `MacControl+TextAcknowledgment.swift` | Wait for focus and editable text delivery evidence; text the app altered as it arrived ends the wait once the app has gone quiet |

extension MacControl {
    func waitForTextFocus(pid: Int32, target: MacAXActTarget?, clickPoint: CGPoint?, signals: MacWaitSignals,
                          context: MacOperationContext) async -> MacAXActTarget? {
        var editor: MacAXActTarget?
        let end = await macSettle("text_focus", signals: signals, patience: 0.75) {
            guard !Task.isCancelled,
                  actingPID(context: context) == pid else { return false }
            if let focused = accessibilityActSource(context: context).focusedElement(pid: pid, context: context),
               accessibilityActSource(context: context).acceptsTextInput(focused, context: context) {
                let related = target.map { accessibilityActSource(context: context).matchesTextInputTarget(focused, target: $0, context: context) } ?? (
                    clickPoint == nil)
                let containsPoint = clickPoint.map { point in
                    focused.frame.map { CGRect(x: $0.x, y: $0.y, width: $0.w, height: $0.h).contains(point) } ?? false
                } ?? true
                let compactEditorOwner = target.map { hit in
                    if MacActClosedLoop.canType(role: hit.role) || ["AXStaticText", "AXText"].contains(hit.role) { return true }
                    guard ["AXButton", "AXPopUpButton", "AXMenuButton"].contains(hit.role),
                          let frame = hit.frame, frame.w <= 320, frame.h <= 80, let point = clickPoint else { return false }
                    return CGRect(x: frame.x, y: frame.y, width: frame.w, height: frame.h).contains(point)
                } ?? false
                if clickPoint == nil ? related : containsPoint || (related && compactEditorOwner) {
                    editor = focused
                    return true
                }
            }
            return false
        }
        return end.isHeld ? editor : nil
    }
    func waitForTextInput(
        pid: Int32, target: MacAXActTarget? = nil,
        selectedAll: Bool = false, value: String? = nil,
        changedFrom before: MacAXTextInput? = nil,
        signals: MacWaitSignals, context: MacOperationContext
    ) async -> MacAXTextInput? {
        var observed: MacAXTextInput?
        var hasChanged = false
        let end = await macSettle("text_input", signals: signals, patience: 0.75, quiet: hasChanged ? MacThingWatch.quiet : nil) {
            guard !Task.isCancelled,
                  actingPID(context: context) == pid else { return false }
            guard let focused = accessibilityActSource(context: context).focusedElement(pid: pid, context: context),
                  target.map({ accessibilityActSource(context: context).matchesTextInputTarget(focused, target: $0, context: context) }) ?? true,
                  let input = accessibilityActSource(context: context).textInput(focused, context: context) else { return false }
            hasChanged = before.map { $0.value != input.value } ?? false
            if !selectedAll || input.selection == NSRange(location: 0, length: input.value.utf16.count),
               value == nil || input.value == value,
               before.map({ input.value != $0.value || input.selection != $0.selection }) ?? true {
                observed = input
                return true
            }
            return false
        }
        return end.isHeld ? observed : nil
    }
}
