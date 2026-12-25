import ApplicationServices
import CoreFoundation
import Foundation
import NativeAgentCore
// Blueprint: | `MacWindowPage.swift` | `MacWindowPage`: the page a window shows, by its largest outermost web area: title and address as the walk met them and as they read again after the look, and the words selected in it, when the field that holds them has the keyboard in that window and is no secret one; `address`, an accessibility address as text |

struct MacWindowPage: Sendable {
    struct Now: Sendable {
        let title: String?
        let address: String?
        let selected: String?
    }

    let area: MacAXNativeElementIdentity
    let title: String?
    let address: String?

    init?(_ read: MacAXRead, source: SystemMacAXElementSource) {
        let areas = read.snapshot.nodes.filter { $0.attributes.role == "AXWebArea" }
        let outer = areas.filter { area in
            !areas.contains { $0.path.count < area.path.count && area.path.starts(with: $0.path) }
        }
        func size(_ node: MacAXNode) -> Double { node.attributes.frame.map { $0.w * $0.h } ?? 0 }
        guard let main = outer.max(by: { size($0) < size($1) }), let element = main.element.flatMap(source.element) else { return nil }
        area = MacAXNativeElementIdentity(element: element)
        title = main.attributes.title
        address = main.attributes.address
    }

    static func address(_ raw: CFTypeRef?) -> String? {
        guard let raw else { return nil }
        if CFGetTypeID(raw) == CFURLGetTypeID() { return (raw as! CFURL as URL).absoluteString }
        return CFGetTypeID(raw) == CFStringGetTypeID() ? raw as! CFString as String : nil
    }

    func now(in window: MacAXNativeElementIdentity?, pid: Int32, context: MacOperationContext) -> Now? {
        let element = area.element
        return MacAXExecutionLane.sync {
            try? MacAccessibilityReader.withReadBudget(context: context.with(\.evidence, nil)) { context in
                guard try MacAXAttributeRead.checkedText(element, kAXRoleAttribute, context: context) == "AXWebArea" else {
                    throw MacAccessibilityReader.NativeReadFailure(detail: "The page's web area is gone.")
                }
                return Now(title: MacAXAttributeRead.copyLabel(element, role: "AXWebArea", context: context).identity,
                           address: Self.address(try MacAXAttributeRead.checkedRaw(element, kAXURLAttribute, context: context)),
                           selected: try? MacAXAttributeRead.node(context: context) { context -> String? in
                               guard let window, let words = MacPointerSight.selected(in: window.element, of: AXUIElementCreateApplication(pid),
                                                                                      context: context),
                                     words == Self.selection(in: element, context: context) else { return nil }
                               return words
                           })
            }
        }
    }

    static func selection(in area: AXUIElement, context: MacOperationContext) -> String? {
        guard let range = MacAXAttributeRead.copyRaw(area, "AXSelectedTextMarkerRange", context: context) else { return nil }
        return (try? MacAXAttributeRead.checkedParameterized(area, "AXStringForTextMarkerRange", range, context: context)) as? String
    }
}
