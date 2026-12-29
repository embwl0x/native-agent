import AppKit
import ApplicationServices
import CoreText
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MacWindowThing.swift` | `MacWindowThing`: what an act is about, read the same way before it, while it settles and after it, each fact there, not there or not read (`MacFact`): which app is in front and whether the act or the user can have brought it there, the app's version, whether it runs, how many windows and documents it has, each window by its number and title up to twenty-four, which of its windows is in front, the sheet that is up in it and on which window, that window's file, unsaved changes (the close button's mark or an "Edited" button within the title bar's height, and none only when that mark went from a window that names a file; otherwise not known), sheets, popovers, title, place and size, the focused element with how much is selected in it, how far that reaches, its caret, a digest of its value, whether it is known to hold no secret (`labelNamesNoSecret`) and only then its length and, when it is one short line of a text field, the value itself, and whether the selection is bold, and whether the clipboard changed |

struct MacWindowThing: Sendable {
    struct Front: Sendable, Equatable {
        let pid: pid_t
        let name: String
    }

    struct Sheet: Sendable, Equatable {
        let name: String
        let owner: String
    }

    enum Mover: Sendable { case act, person, unknown }

    enum SelectionReach: Int, Sendable { case insertionPoint, part, paragraph }

    var at = ProcessInfo.processInfo.systemUptime
    var running = true
    var name: String?
    var front = MacFact<Front>.unread
    var mover = Mover.unknown
    var version: String?
    var file = MacFact<String>.unread
    var edited = MacFact<Bool>.unread
    var windows = MacFact<Int>.unread
    var documents = MacFact<Int>.unread
    var open = MacFact<[Int: String]>.unread
    var sheet = MacFact<Sheet>.unread
    var window = MacFact<MacAXNativeElementIdentity>.unread
    var sheets = MacFact<[MacAXNativeElementIdentity]>.unread
    var popovers = MacFact<[MacAXNativeElementIdentity]>.unread
    var title = MacFact<String>.unread
    var frame = MacFact<MacAXFrame>.unread
    var minimized = MacFact<Bool>.unread
    var fullScreen = MacFact<Bool>.unread
    var focus = MacFact<MacAXNativeElementIdentity>.unread
    var selected = MacFact<Int>.unread
    var caret = MacFact<NSRange>.unread
    var reach = MacFact<SelectionReach>.unread
    var value = MacFact<String>.unread
    var holdsNoSecret = false
    var text: String?
    var length: Int?
    var bold = MacFact<Bool>.unread
    var clipboard = 0

    var standing: MacKnownControl.Standing { .init(filed: file.value != nil, edited: edited.value) }

    static let mostWindows = 24
    private static let mostTextShown = 80

    static func read(pid: Int32, since before: MacWindowThing? = nil, shapeOf target: MacAXNativeElementIdentity? = nil, context: MacOperationContext) -> MacWindowThing? {
        guard pid > 0, !PersonOnlyWindows.isOwnProcess(pid) else { return nil }
        var thing = MacWindowThing()
        thing.clipboard = NSPasteboard.general.changeCount
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else {
            thing.running = false
            thing.name = before?.name
            return thing
        }
        thing.name = app.localizedName
        if let front = MacKeyFront.app(), !PersonOnlyWindows.isOwnProcess(front.pid) {
            thing.front = .present(Front(pid: front.pid, name: front.localizedName ?? front.bundleIdentifier ?? "Another app"))
        }
        if let before {
            thing.mover = MacPersonInput.pressed(since: before.at, settle: 0) != nil ? .person : MacPersonInput.hearsPresses ? .act : .unknown
        }
        let info = app.bundleURL.flatMap { CFBundleCopyInfoDictionaryInDirectory($0 as CFURL) as NSDictionary? }
        thing.version = info?["CFBundleVersion"] as? String ?? info?["CFBundleShortVersionString"] as? String
        let edits = editsDocuments(info)
        let context = context.with(\.evidence, nil).with(\.attributeGaps, nil)
        return MacAXExecutionLane.sync {
            let element = AXUIElementCreateApplication(pid)
            thing.window = MacFact(first: MacWindowSurface.current(kAXFocusedWindowAttribute, of: element, context))
            let shaped = target ?? (before?.window ?? thing.window).value
            if let shaped { thing.readShape(of: shaped.element, context: context) }
            if let current = thing.window.value?.element {
                thing.file = MacFact { try MacAXWindowIdentity.file(of: current, context: context)?.path }
                thing.edited = MacFact(known: marksEdits(current, context: context))
                let sheets = shaped == thing.window.value ? thing.sheets.value : MacWindowSurface.sheets(on: current, context)
                thing.sheet = sheet(on: current, sheets: sheets, context: context)
            } else if thing.window == .absent { (thing.file, thing.sheet) = (.absent, .absent) }
            if let listed = MacWindowSurface.members(element, kAXWindowsAttribute, context) {
                thing.windows = .present(listed.count)
                if listed.count <= mostWindows {
                    thing.documents = MacFact { try listed.filter { try isDocument($0.element, edits: edits, context: context) }.count }
                    let named = listed.compactMap { window in MacSeat.number(of: window.element).map { ($0, title(of: window.element, context: context)) } }
                    if named.count == listed.count { thing.open = .present(Dictionary(named) { first, _ in first }) }
                }
            }
            thing.focus = MacFact(first: MacWindowSurface.current(kAXFocusedUIElementAttribute, of: element, context))
            if let focused = thing.focus.value?.element { thing.readFocus(focused, context: context) }
            return thing
        }
    }

    private static func title(of window: AXUIElement, context: MacOperationContext) -> String {
        MacAXAttributeRead.copyString(window, kAXTitleAttribute, context: context) ?? ""
    }

    private static func sheet(on window: AXUIElement, sheets: [MacAXNativeElementIdentity]?, context: MacOperationContext) -> MacFact<Sheet> {
        func up(_ sheet: AXUIElement, on owner: AXUIElement?) -> MacFact<Sheet> {
            let name = [kAXTitleAttribute, kAXDescriptionAttribute].lazy
                .compactMap { MacAXAttributeRead.copyString(sheet, $0, context: context) }.first { !$0.isEmpty }
            return .present(Sheet(name: name ?? "", owner: owner.map { title(of: $0, context: context) } ?? ""))
        }
        if MacAXAttributeRead.copyString(window, kAXRoleAttribute, context: context) == kAXSheetRole {
            return up(window, on: MacAXAttributeRead.copyElement(window, kAXParentAttribute, context: context))
        }
        guard let sheets else { return .unread }
        return sheets.first.map { up($0.element, on: window) } ?? .absent
    }

    private mutating func readShape(of window: AXUIElement, context: MacOperationContext) {
        if let children = MacWindowSurface.members(window, kAXChildrenAttribute, context),
           let attachments = MacWindowSurface.attachments(among: children, context) {
            sheets = .present(attachments.sheets)
            popovers = .present(attachments.popovers)
        }
        title = MacFact { try MacAXAttributeRead.string(MacAXAttributeRead.checkedRaw(window, kAXTitleAttribute, context: context), attribute: kAXTitleAttribute) }
        frame = MacFact { try MacAXAttributeRead.checkedFrame(window, context: context) }
        minimized = MacFact { try MacAXAttributeRead.checkedBool(window, kAXMinimizedAttribute, context: context) }
        fullScreen = MacFact { try MacAXAttributeRead.checkedBool(window, "AXFullScreen", context: context) }
    }

    private mutating func readFocus(_ focused: AXUIElement, context: MacOperationContext) {
        guard let kind = try? MacAXAttributeRead.checkedBatch(focused, [kAXRoleAttribute, kAXSubroleAttribute], context: context),
              let role = try? MacAXAttributeRead.string(kind[kAXRoleAttribute], attribute: kAXRoleAttribute),
              let subrole = try? MacAXAttributeRead.string(kind[kAXSubroleAttribute], attribute: kAXSubroleAttribute) ?? "",
              !MacActClosedLoop.isSecureField(role: role, subrole: subrole) else { return }
        caret = MacFact {
            guard let raw = try MacAXAttributeRead.checkedRaw(focused, kAXSelectedTextRangeAttribute, context: context) else { return nil }
            guard let range = MacAXAttributeRead.textRange(raw) else {
                throw MacAccessibilityReader.NativeReadFailure(detail: "Accessibility \(kAXSelectedTextRangeAttribute) returned no range.")
            }
            return range
        }
        selected = switch caret {
        case .present(let range): .present(range.length)
        case .absent: MacFact { try Self.selectedCount(focused, context: context) }
        case .unread: .unread
        }
        var text: String?
        value = MacFact {
            guard let raw = try MacAXAttributeRead.checkedRaw(focused, kAXValueAttribute, context: context) else { return nil }
            text = raw as? String
            guard let said = text ?? SystemMacAXElementSource.stringifiedValue(raw) else {
                throw MacAccessibilityReader.NativeReadFailure(detail: "Accessibility \(kAXValueAttribute) returned a value that cannot be compared.")
            }
            return SHA256Hex.of(utf8: said)
        }
        if let text {
            holdsNoSecret = !MacScreenViewBuilder.isSecretField(role: role, subrole: subrole, label: nil, value: text)
                && MacAXAttributeRead.labelNamesNoSecret(focused, role: role, frame: MacAXAttributeRead.copyFrame(focused, context: context), context: context)
            if holdsNoSecret {
                let count = text.count
                length = count
                if count <= Self.mostTextShown, !text.contains(where: \.isNewline), ["AXTextField", "AXTextArea", "AXComboBox"].contains(role) {
                    self.text = MacActClosedLoop.receiptText(text)
                }
            }
        }
        guard let range = caret.value else { return }
        reach = MacFact(known: Self.reach(of: range, in: text))
        bold = MacFact(known: Self.isBold(range, in: focused, context: context))
    }

    private static func selectedCount(_ focused: AXUIElement, context: MacOperationContext) throws -> Int? {
        for attribute in [kAXSelectedRowsAttribute, kAXSelectedChildrenAttribute] {
            do {
                if let count = try MacAXAttributeRead.arrayCount(focused, attribute, context: context) { return count }
            } catch let failure as MacAXAttributeRead.ElementAttributeFailure where failure.status == .noValue { continue }
        }
        return nil
    }

    private static func reach(of range: NSRange, in text: String?) -> SelectionReach? {
        guard range.length > 0 else { return .insertionPoint }
        guard let text = text as NSString?, NSMaxRange(range) <= text.length else { return nil }
        let paragraph = text.paragraphRange(for: range)
        var content = paragraph
        while content.length > 0, let last = Unicode.Scalar(text.character(at: NSMaxRange(content) - 1)),
              CharacterSet.newlines.contains(last) { content.length -= 1 }
        return range.location == paragraph.location && NSMaxRange(range) >= NSMaxRange(content) ? .paragraph : .part
    }

    private static func isBold(_ range: NSRange, in focused: AXUIElement, context: MacOperationContext) -> Bool? {
        var selection = CFRange(location: range.location, length: range.length)
        guard range.length > 0, range.length <= MacKeySyntax.maxTextCharacters, let raw = unsafe AXValueCreate(.cfRange, &selection),
              let read = try? MacAXAttributeRead.checkedParameterized(focused, kAXAttributedStringForRangeParameterizedAttribute, raw, context: context),
              let text = read as? NSAttributedString, text.length == range.length else { return nil }
        var bold: Bool?
        var offset = 0
        while offset < text.length {
            var run = NSRange()
            guard let font = unsafe text.attribute(NSAttributedString.Key("AXFont"), at: offset, effectiveRange: &run) as? [String: Any],
                  let name = font["AXFontName"] as? String, NSMaxRange(run) > offset else { return nil }
            let face = CTFontCreateWithName(name as CFString, 0, nil)
            guard CTFontCopyPostScriptName(face) as String == name else { return nil }
            let trait = CTFontGetSymbolicTraits(face).contains(.traitBold)
            if let bold, bold != trait { return nil }
            bold = trait
            offset = NSMaxRange(run)
        }
        return bold
    }

    private static let editMarks: Set<String> = {
        guard let words = Bundle(for: NSDocument.self).url(forResource: "AutosaveButton", withExtension: "loctable"),
              let languages = NSDictionary(contentsOf: words) as? [String: Any] else { return [] }
        return Set(languages.values.compactMap { $0 as? [String: String] }.flatMap { [$0["Edited"], $0["Not Saved"]].compactMap { $0 } })
    }()

    static func documentTitle(_ title: String?) -> String? {
        let edges = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "*•"))
        guard var name = title?.trimmingCharacters(in: edges) else { return nil }
        if let split = name.lastIndex(where: { "—–-(".contains($0) }) {
            let mark = name[name.index(after: split)...].trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ")")))
            if editMarks.contains(mark) { name = name[..<split].trimmingCharacters(in: edges) }
        }
        return name.isEmpty ? nil : name
    }

    static func marksEdits(_ window: AXUIElement, context: MacOperationContext) -> Bool? {
        func frame(_ element: AXUIElement) -> MacAXFrame? { try? MacAXAttributeRead.checkedFrame(element, context: context) }
        let close = MacAXAttributeRead.copyElement(window, kAXCloseButtonAttribute, context: context)
        let marked = MacAXAttributeRead.copyBool(window, kAXEditedAttribute, context: context)
            ?? close.flatMap { MacAXAttributeRead.copyBool($0, kAXEditedAttribute, context: context) }
        guard marked != true, let top = frame(window)?.y, let button = close.flatMap(frame),
              let children = MacWindowSurface.members(window, kAXChildrenAttribute, context) else { return marked }
        return children.contains { child in
            MacAXAttributeRead.copyString(child.element, kAXRoleAttribute, context: context) == kAXMenuButtonRole
                && frame(child.element).map { $0.y >= top && $0.y + $0.h / 2 <= 2 * (button.y + button.h / 2) - top } == true
                && [kAXTitleAttribute, kAXDescriptionAttribute].contains { attribute in
                    MacAXAttributeRead.copyString(child.element, attribute, context: context).map { editMarks.contains($0) } == true
                }
        } ? true : marked
    }

    private static func isDocument(_ window: AXUIElement, edits: Bool, context: MacOperationContext) throws -> Bool {
        if try MacAXWindowIdentity.file(of: window, context: context) != nil { return true }
        guard edits, try MacAXAttributeRead.checkedText(window, kAXSubroleAttribute, context: context) == kAXStandardWindowSubrole,
              let zoom = try MacAXAttributeRead.checkedRaw(window, kAXZoomButtonAttribute, context: context),
              CFGetTypeID(zoom) == AXUIElementGetTypeID() else { return false }
        return try MacAXAttributeRead.checkedBool(zoom as! AXUIElement, kAXEnabledAttribute, context: context) == true
    }

    private static func editsDocuments(_ info: NSDictionary?) -> Bool {
        guard let types = info?["CFBundleDocumentTypes"] as? [[String: Any]] else { return false }
        return types.contains { ($0["CFBundleTypeRole"] as? String) == "Editor" }
    }
}
