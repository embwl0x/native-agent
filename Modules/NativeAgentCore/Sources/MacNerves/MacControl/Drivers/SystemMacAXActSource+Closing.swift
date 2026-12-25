import ApplicationServices
import CoreFoundation
import Foundation
// Blueprint: | `SystemMacAXActSource+Closing.swift` | `SystemMacAXActSource`: the button that closes the sheet, dialog or popover around a control, known by what the system marks it as and never by its words: the cancel or close button, a file panel's by its identifier, else the button the agent named unless it aimed at the surface itself, else a default that stands alone |

public struct MacAXClosingButton: Sendable {
    public let target: MacAXActTarget
    public let isMarked: Bool
}

extension SystemMacAXActSource {
    public func closingButton(for target: MacAXActTarget, aimedAtSurface: Bool, context: MacOperationContext) -> MacAXClosingButton? {
        MacAXExecutionLane.sync {
            guard let named = element(target.handle) else { return nil }
            var surface = named
            while !isModal(surface, context: context) {
                guard let parent = MacAXAttributeRead.parent(surface, context: context) else {
                    return aimedAtSurface ? nil : closing(named, isMarked: false, context: context)
                }
                surface = parent
            }
            func marked(_ attribute: String) -> AXUIElement? { MacAXAttributeRead.copyElement(surface, attribute, context: context) }
            let away = marked(kAXCancelButtonAttribute) ?? marked(kAXCloseButtonAttribute)
                ?? MacFilePanel.cancelButton(of: surface, context: context), usual = marked(kAXDefaultButtonAttribute)
            if let away { return closing(away, isMarked: true, context: context) }
            if !aimedAtSurface, let own = closing(named, isMarked: usual.map { CFEqual($0, named) } == true, context: context) { return own }
            let buttons = MacAXAttributeRead.copyElementArray(surface, kAXChildrenAttribute, context: context).filter { isButton($0, context: context) }
            return buttons.count == 1 ? usual.flatMap { closing($0, isMarked: true, context: context) } : nil
        }
    }

    private func isModal(_ element: AXUIElement, context: MacOperationContext) -> Bool {
        let role = MacAXAttributeRead.copyString(element, kAXRoleAttribute, context: context) ?? ""
        return [kAXSheetRole, "AXPopover"].contains(role)
            || MacAXAttributeRead.copyString(element, kAXSubroleAttribute, context: context).map { MacPerceptionCompiler.modalSubroles.contains($0) } == true
            || role == kAXWindowRole && MacAXAttributeRead.copyBool(element, kAXModalAttribute, context: context) == true
    }

    private func isButton(_ element: AXUIElement, context: MacOperationContext) -> Bool {
        MacAXAttributeRead.copyString(element, kAXRoleAttribute, context: context) == kAXButtonRole
    }

    private func closing(_ element: AXUIElement, isMarked: Bool, context: MacOperationContext) -> MacAXClosingButton? {
        guard isButton(element, context: context) else { return nil }
        return describe(element, context: context).map { MacAXClosingButton(target: $0, isMarked: isMarked) }
    }
}
