// Blueprint: | `MacFocusAnswer.swift` | `MacFocusAnswer`: what a key moved inside the app it went to, read from the app's focused element: the focus moved or left, its selection or insertion point moved, its value changed; a change is two successful reads that differ, a failed read never counts, and a value is read only after the same element's role and subrole read as not secure |
import ApplicationServices
import Foundation
import NativeAgentCore

struct MacFocusAnswer: Sendable {
    let pid: Int32
    let element: MacAXNativeElementIdentity?
    let value: String?
    let selection: NSRange?

    static func read(pid: Int32, context: MacOperationContext) -> MacFocusAnswer? {
        guard !PersonOnlyWindows.isOwnProcess(pid) else { return nil }
        let context = context.with(\.evidence, nil)
        return MacAXExecutionLane.sync {
            let raw: CFTypeRef?
            do { raw = try MacAXAttributeRead.checkedRaw(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute, context: context) }
            catch { return nil }
            guard let raw else { return MacFocusAnswer(pid: pid, element: nil, value: nil, selection: nil) }
            guard CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
            let focused = raw as! AXUIElement
            return MacFocusAnswer(pid: pid, element: MacAXNativeElementIdentity(element: focused), value: value(of: focused, context: context),
                selection: MacAXAttributeRead.textRange(try? MacAXAttributeRead.checkedRaw(focused, kAXSelectedTextRangeAttribute, context: context)))
        }
    }

    private static func value(of element: AXUIElement, context: MacOperationContext) -> String? {
        let role: String?, subrole: String?
        do {
            let metadata = try MacAXAttributeRead.checkedBatch(element, [kAXRoleAttribute, kAXSubroleAttribute], context: context)
            role = try MacAXAttributeRead.string(metadata[kAXRoleAttribute], attribute: kAXRoleAttribute)
            subrole = try MacAXAttributeRead.string(metadata[kAXSubroleAttribute], attribute: kAXSubroleAttribute)
        } catch { return nil }
        guard let role, !MacActClosedLoop.isSecureField(role: role, subrole: subrole),
              let raw = try? MacAXAttributeRead.checkedBatch(element, [kAXValueAttribute], context: context)[kAXValueAttribute] else { return nil }
        return CFGetTypeID(raw) == CFStringGetTypeID() ? raw as! CFString as String : SystemMacAXElementSource.stringifiedValue(raw)
    }

    func change(context: MacOperationContext) -> String? {
        guard let now = Self.read(pid: pid, context: context) else { return nil }
        if now.element != element { return now.element == nil ? "The focus left the focused element." : "The focus moved to another element." }
        if let was = selection, let selection = now.selection, selection != was { return "The selection or insertion point moved." }
        if let was = value, let value = now.value, value != was { return "The focused element's value changed." }
        return nil
    }
}
