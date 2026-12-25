import Foundation
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `MacScreenPageCompiler.swift` | Structural AX reading order, scoped alias folding, whole sentences, secret redaction and exact related actions |

public enum MacScreenPageCompiler {
    static func ownName(_ attributes: MacAXAttributes, text: String?) -> String? {
        guard let text, !text.allSatisfy({ $0.isWhitespace || "•◦‣⁃".contains($0) }),
              text != attributes.role, text != MacScreenRender.kindName(role: attributes.role) else { return nil }
        return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func sectionName(_ attributes: MacAXAttributes, name: String?) -> String? {
        switch attributes.subrole ?? attributes.role {
        case "AXLandmarkNavigation": return name ?? "Navigation"
        case "AXLandmarkMain": return name ?? "Main content"
        case "AXLandmarkComplementary": return name ?? "Sidebar"
        case "AXOutline": return name ?? (attributes.frame.map { $0.h > $0.w } == true ? "Sidebar" : "Outline")
        default: return nil
        }
    }

    public struct Compilation: Sendable {
        public let page: NativePage
        public let blocks: JSONValue
        let unreadableEditorCount: Int
    }

    public static func compile(snapshot: MacAXTreeSnapshot, redactedNodes: [JSONValue], percept: MacLookPercept,
                               frameID: String, isFront: Bool, menuReading: MacMenuBar.Reading?,
                               settableAttributes: (MacAXNode) -> [String]) throws -> Compilation {
        try withoutActuallyEscaping(settableAttributes) { settableAttributes in
            let page = PageCompilation(snapshot: snapshot, redactedNodes: redactedNodes, percept: percept, frameID: frameID,
                isFront: isFront, menuReading: menuReading, settableAttributes: settableAttributes)
            page.openPage()
            try page.ownCaptions()
            page.classifyEditors()
            try page.foldControls()
            try page.findCompositeRows()
            try page.nameControls()
            try page.titleDocuments()
            try page.prepareSections()
            try page.renderReadingOrder()
            return try page.finish()
        }
    }

    static let menuHint = " — act target \"File > Save\" presses an item; mac.menu lists them whole."

    static func withoutMenuHint(_ page: String) -> String {
        page.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            line.contains("Menus: ") && line.hasSuffix(menuHint) ? String(line.dropLast(menuHint.count)) : String(line)
        }.joined(separator: "\n")
    }

    static func actLine(frameID: String) -> String {
        "mac.act {frame_id:\"\(frameID)\", handle:\"<handle>\", verb:\"<verb>\"}. For a verb's own [handle], use press or the verb in parentheses."
    }

    static func unnamedInputKind(_ role: String) -> String? {
        switch role {
        case "AXTextField", "AXTextArea": "text field"
        case "AXSearchField": "search field"
        case "AXSecureTextField": "secure field"
        case "AXComboBox": "combo box"
        case "AXCheckBox": "checkbox"
        case "AXRadioButton": "radio button"
        case "AXSlider": "slider"
        case "AXIncrementor": "stepper"
        case "AXPopUpButton": "pop-up menu"
        case "AXDateField": "date field"
        default: nil
        }
    }

    static func display(_ value: JSONValue?) -> String? {
        if case .string(let text)? = value { return text.isEmpty ? nil : text }
        if case .object(let fields)? = value, fields["redacted"] == .bool(true) { return "⟨redacted⟩" }
        return nil
    }
}
