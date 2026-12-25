import ApplicationServices
import Foundation
import NativeAgentCore
// Blueprint: | `MacCommandWindow.swift` | Which window a menu command would act on, read from the app itself just before it is pressed: its focused window, or its main window when it has none focused. It must be the window the act looked at, or that window's own sheet, still holding the same document (a new one saved for the first time under its own name is the same); an unreadable answer refuses, and an app with no focused or main window takes the command itself |

enum MacCommandWindow {
    static func owner(of app: AXUIElement, context: MacOperationContext) throws -> AXUIElement? {
        try window(kAXFocusedWindowAttribute, of: app, context: context) ?? window(kAXMainWindowAttribute, of: app, context: context)
    }

    static func refusal(for command: String, from sighted: MacAXWindowIdentity, context: MacOperationContext) -> String? {
        let context = context.with(\.evidence, nil)
        let command = MacActClosedLoop.receiptText(command) ?? "[redacted]"
        let unread = "I couldn't confirm which window would receive \(command)."
        return MacAXExecutionLane.sync {
            do {
                let app = AXUIElementCreateApplication(sighted.pid)
                guard let owner = try Self.owner(of: app, context: context) else { return nil }
                var node = owner
                for _ in 0..<MacAXLimits.hardMaxDepth {
                    if let native = sighted.nativeWindow, CFEqual(node, native.element) {
                        return sighted.holdsDocument(context: context) ? nil : "I couldn't confirm that the window still holds the document I looked at for \(command)."
                    }
                    guard try MacAXAttributeRead.checkedText(node, kAXRoleAttribute, context: context) == kAXSheetRole,
                          let parent = try window(kAXParentAttribute, of: node, context: context) else { break }
                    node = parent
                }
                let title = try MacAXAttributeRead.checkedText(owner, kAXTitleAttribute, context: context)
                let destination = title.isEmpty ? "a window with no name" : "\"\(MacActClosedLoop.receiptText(title) ?? "[redacted]")\""
                let expected = sighted.title.flatMap { MacActClosedLoop.receiptText($0) }.map { "\"\($0)\"" } ?? "the window I looked at"
                return "\(command) would act on \(destination), not on \(expected)."
            } catch { return unread }
        }
    }

    private static func window(_ attribute: String, of element: AXUIElement, context: MacOperationContext) throws -> AXUIElement? {
        guard let raw = try MacAXAttributeRead.checkedRaw(element, attribute, context: context) else { return nil }
        guard CFGetTypeID(raw) == AXUIElementGetTypeID() else {
            throw MacAccessibilityReader.NativeReadFailure(detail: "Accessibility \(attribute) returned a non-element value.")
        }
        return (raw as! AXUIElement)
    }
}
