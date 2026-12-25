import ApplicationServices
import Foundation
import Synchronization
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `MacFilePanel.swift` | An open or save panel known by the identifier the system gives it, met by walking out from the target; its folder control says the folder's name (`place`) and its listing the address (`folder`, the parent of what it lists under that name), its file name only from its own name field and only as a readable leaf, and the pressed control is known as its commit button or an answer to a question it asks; its cancel button is known the same way |

struct MacFilePanel: Sendable {
    let element: MacAXNativeElementIdentity
    let owner: MacAXNativeElementIdentity?
    let saves: Bool
    let place: String?
    let folder: URL?
    let controls: [MacAXNativeElementIdentity]
    let nameField: MacAXNativeElementIdentity?
    let name: String?
    let asks: Bool
    let commits: Bool

    private struct Request: Sendable {
        let panel: MacAXNativeElementIdentity
        let folder: URL
    }

    private static let requests = Mutex<[Request]>([])

    var requestedFolder: URL? {
        Self.requests.withLock { $0.first { $0.panel == element }?.folder }
    }

    func settled(_ folder: URL) {
        Self.requests.withLock { $0.removeAll { $0.panel == element && $0.folder == folder } }
    }

    func requested(_ folder: URL, context: MacOperationContext) {
        guard saves else { return }
        let stale = Self.requests.withLock { $0.map(\.panel) }.filter { !context.liveWindows.stands($0, until: context.readsUntil) }
        Self.requests.withLock {
            $0.removeAll { $0.panel == element || stale.contains($0.panel) }
            $0.append(Request(panel: element, folder: folder))
        }
    }

    static func on(_ window: MacAXNativeElementIdentity, context: MacOperationContext) -> [MacFilePanel]? {
        MacAXExecutionLane.sync {
            guard let sheets = MacWindowSurface.sheets(on: window.element, context) else { return nil }
            var panels: [MacFilePanel] = []
            for item in [window] + sheets {
                guard let role = MacAXAttributeRead.copyString(item.element, kAXRoleAttribute, context: context),
                      role == kAXWindowRole || role == kAXSheetRole else { continue }
                if let saves = saves(item.element, context: context) {
                    panels.append(read(item.element, saves: saves, role: role, target: item.element, question: nil, context: context))
                }
            }
            return panels
        }
    }

    var destination: URL? {
        guard let folder, let name, !name.isEmpty, name != ".", name != "..", !name.contains("/") else { return nil }
        return folder.appendingPathComponent(name, isDirectory: false)
    }

    static func holding(_ target: AXUIElement, context: MacOperationContext) -> MacFilePanel? {
        let context = context.with(\.evidence, nil)
        return MacAXExecutionLane.sync {
            var question: AXUIElement?
            var next: AXUIElement? = target
            for _ in 0..<MacAXLimits.hardMaxDepth {
                guard let node = next, let role = MacAXAttributeRead.copyString(node, kAXRoleAttribute, context: context) else { return nil }
                if role == kAXSheetRole || role == kAXWindowRole {
                    if let saves = saves(node, context: context) {
                        return read(node, saves: saves, role: role, target: target, question: question, context: context)
                    }
                    guard role == kAXSheetRole, question == nil else { return nil }
                    question = node
                }
                next = MacAXAttributeRead.parent(node, context: context)
            }
            return nil
        }
    }

    static func saves(_ element: AXUIElement, context: MacOperationContext) -> Bool? {
        switch MacAXAttributeRead.copyString(element, kAXIdentifierAttribute, context: context) {
        case "save-panel": true
        case "open-panel": false
        default: nil
        }
    }

    static func cancelButton(of panel: AXUIElement, context: MacOperationContext) -> AXUIElement? {
        guard saves(panel, context: context) != nil else { return nil }
        let source = SystemMacAXElementSource()
        return nodes(of: panel, source: source, context: context).lazy.filter { $0.attributes.role == kAXButtonRole }
            .compactMap { $0.element.flatMap(source.element) }
            .first { MacAXAttributeRead.copyString($0, kAXIdentifierAttribute, context: context) == "CancelButton" }
    }

    private static let listings: Set<String> = [kAXOutlineRole, kAXTableRole, kAXBrowserRole, kAXListRole]

    private static func nodes(of panel: AXUIElement, source: SystemMacAXElementSource, context: MacOperationContext) -> [MacAXNode] {
        MacAccessibilityReader.walk(source: source, root: source.mint(panel), descendInto: { ref in
            source.element(ref).flatMap { MacAXAttributeRead.copyString($0, kAXRoleAttribute, context: context) }.map { !listings.contains($0) } ?? false
        }, context: context).nodes
    }

    private static func read(_ panel: AXUIElement, saves: Bool, role: String, target: AXUIElement, question: AXUIElement?,
                             context: MacOperationContext) -> MacFilePanel {
        func identifier(_ element: AXUIElement) -> String? { MacAXAttributeRead.copyString(element, kAXIdentifierAttribute, context: context) }
        func isButton(_ attribute: String, of owner: AXUIElement) -> Bool {
            MacAXAttributeRead.copyElement(owner, attribute, context: context).map { CFEqual($0, target) } == true
        }
        let source = SystemMacAXElementSource()
        let nodes = nodes(of: panel, source: source, context: context)
        func element(_ node: MacAXNode) -> AXUIElement? { node.element.flatMap(source.element) }
        let control = nodes.lazy.filter { $0.attributes.role == kAXPopUpButtonRole }.compactMap(element)
            .first { identifier($0) == "where popup" }
        let place = control.flatMap { MacAXAttributeRead.copyString($0, kAXValueAttribute, context: context)?.trimmedNonEmpty }
        let folder = place.flatMap { address(of: $0, in: nodes.filter { listings.contains($0.attributes.role) }.compactMap(element), context: context) }
        let field = nodes.first { $0.attributes.role == kAXTextFieldRole && element($0).flatMap(identifier) == "saveAsNameTextField" }
        let name = field.flatMap { field in
            field.attributes.value.flatMap { MacControl.textIsReadable($0, at: field, in: nodes, valueChars: .max) ? $0 : nil }
        }
        return MacFilePanel(element: .init(element: panel),
            owner: role == kAXSheetRole ? MacAXAttributeRead.parent(panel, context: context).map(MacAXNativeElementIdentity.init(element:)) : nil,
            saves: saves, place: place, folder: folder,
            controls: [control, field.flatMap(element), MacAXAttributeRead.copyElement(panel, kAXCancelButtonAttribute, context: context)]
                .compactMap { $0 }.map(MacAXNativeElementIdentity.init(element:)),
            nameField: field.flatMap(element).map(MacAXNativeElementIdentity.init(element:)), name: name,
            asks: question != nil || MacWindowSurface.sheets(on: panel, context)?.isEmpty != true,
            commits: question.map { !isButton(kAXCancelButtonAttribute, of: $0) }
                ?? (identifier(target) == "OKButton" || isButton(kAXDefaultButtonAttribute, of: panel)))
    }

    private static func fileAddress(_ element: AXUIElement, context: MacOperationContext) -> URL? {
        guard let raw = MacAXAttributeRead.copyRaw(element, kAXURLAttribute, context: context) else { return nil }
        let url: URL? = CFGetTypeID(raw) == CFURLGetTypeID() ? raw as! CFURL as URL
            : CFGetTypeID(raw) == CFStringGetTypeID() ? URL(string: raw as! CFString as String) : nil
        return url.flatMap { $0.isFileURL ? ($0 as NSURL).filePathURL : nil }
    }

    private static func address(of place: String, in listings: [AXUIElement], context: MacOperationContext) -> URL? {
        for listing in listings {
            let browses = MacAXAttributeRead.copyString(listing, kAXRoleAttribute, context: context) == kAXBrowserRole
            let columns = browses ? MacAXAttributeRead.copyElementArray(listing, kAXColumnsAttribute, context: context) : [listing]
            for column in columns.reversed() {
                if let folder = firstListed(column, depth: 6, context: context)?.deletingLastPathComponent(), names(folder, place) { return folder }
            }
        }
        return nil
    }

    private static func firstListed(_ element: AXUIElement, depth: Int, context: MacOperationContext) -> URL? {
        if let url = fileAddress(element, context: context) { return url }
        guard depth > 0 else { return nil }
        for child in MacAXAttributeRead.copyElementArray(element, kAXChildrenAttribute, limit: 4, context: context) {
            if let url = firstListed(child, depth: depth - 1, context: context) { return url }
        }
        return nil
    }

    static func names(_ folder: URL, _ place: String) -> Bool {
        let named = place.split(separator: "\u{2068}", maxSplits: 1).last?.split(separator: "\u{2069}").first.map(String.init) ?? place
        return [folder.lastPathComponent, FileManager.default.displayName(atPath: folder.path)].contains(named)
    }

    static func shows(_ shown: URL, asked: URL) -> Bool {
        [asked, asked.resolvingSymlinksInPath()].contains { $0.standardizedFileURL.path == shown.standardizedFileURL.path }
    }
}
