import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import ApplicationServices
import CoreGraphics
import AppKit
import Carbon
import NativeAgentShared
// Blueprint: | `MacAXActSource.swift` | AX targets retain stage, cause and remedy; window identity and URL evidence stay exact; the app's own front window being another one after an input is that input's answer, read one way for a press and for `MacWindowThing` |

public struct MacAXActTarget: Sendable, Equatable {
    public let handle: Int
    public let role: String
    public let title: String?
    public let value: String?
    public let enabled: Bool?
    public let frame: MacAXFrame?
    public let actions: [String]

    public init(
        handle: Int,
        role: String,
        title: String? = nil,
        value: String? = nil,
        enabled: Bool? = true,
        frame: MacAXFrame? = nil,
        actions: [String] = []
    ) {
        self.handle = handle
        self.role = role
        self.title = title
        self.value = value
        self.enabled = enabled
        self.frame = frame
        self.actions = actions
    }

    public var centre: CGPoint? {
        guard let frame, frame.w > 0, frame.h > 0 else { return nil }
        return CGPoint(x: frame.x + frame.w / 2.0, y: frame.y + frame.h / 2.0)
    }

    public func toJSON(redactingValue: Bool = false) -> JSONValue {
        var object: [String: JSONValue] = [
            "role": .string(role),
            "enabled": enabled.map(JSONValue.bool) ?? .null,
            "actions": .array(actions.map { .string($0) }),
        ]
        object["title"] = title.map { .string(MacAccessibilityReader.truncate($0, to: MacAXLimits.hardValueChars)) } ?? .null
        if redactingValue {
            object["value"] = value.map { MacInjectionResultRedaction.redactedSecret($0) } ?? .null
        } else {
            object["value"] = value.map { .string(MacAccessibilityReader.truncate($0, to: MacAXLimits.hardValueChars)) } ?? .null
        }
        object["frame"] = frame?.toJSON() ?? .null
        return .object(object)
    }
}

public struct MacAXActOutcome: Sendable, Equatable {
    public enum Status: String, Sendable {
        case performed, unanswered, unsupported, failed, invalidTarget, moved
        case unverified
    }
    public let status: Status
    public let emissionAttempted: Bool
    public let cause: String?
    public let nativeCode: Int?
    public let remedy: JSONValue?
    public var rawValue: String { status.rawValue }
    public var isSent: Bool { status == .performed || status == .unanswered }

    static func wasSent(_ receipt: JSONValue) -> Bool {
        guard let outcome = receipt.objectValue?["ax_outcome"]?.stringValue.flatMap(Status.init(rawValue:)) else { return false }
        return outcome == .performed || outcome == .unanswered
    }

    public init(status: Status, emissionAttempted: Bool, cause: String? = nil,
                nativeCode: Int? = nil, remedy: JSONValue? = nil) {
        self.status = status
        self.emissionAttempted = emissionAttempted
        self.cause = cause
        self.nativeCode = nativeCode
        self.remedy = remedy
    }
    public static let performed = Self(status: .performed, emissionAttempted: true)
    public static let unsupported = Self(status: .unsupported, emissionAttempted: false,
        cause: "The target does not support the requested AX operation.")
    public static let invalidTarget = Self(status: .invalidTarget, emissionAttempted: false,
        cause: "The captured AX target no longer resolves.")
    public static let moved = Self(status: .moved, emissionAttempted: false,
        cause: "The text or its selection changed after it was read; nothing was written.")
    public static let failed = Self(status: .failed, emissionAttempted: true,
        cause: "The AX result is unavailable.")

    public var receipt: [String: JSONValue] {
        ["ax_outcome": .string(rawValue), "ax_emission_attempted": .bool(emissionAttempted),
         "ax_cause": cause.map(JSONValue.string) ?? .null,
         "ax_native_code": nativeCode.map { .int(Int64($0)) } ?? .null,
         "remedy": remedy ?? .null]
    }
}

public enum MacAXPidResolution: Sendable, Equatable {
    case resolved(MacAXActTarget)
    case appGone
    case pathNotFound
    case menuPathDrifted
    case windowGone
    case unavailable(String)
}

public struct MacAXWindowRef: Sendable, Equatable {
    public let handle: Int
    public let identity: MacAXWindowIdentity

    public init(handle: Int, identity: MacAXWindowIdentity) {
        self.handle = handle
        self.identity = identity
    }
}

struct MacWindowSurface: Sendable {
    enum Change: String {
        case attached = "A sheet is up on the window."
        case detached = "The sheet is gone."
        case gone = "The window is closed."
        case popover = "A popover is open."
        case front = "Another window of the app is in front now."
    }
    let window: MacAXWindowIdentity
    let sheets: [MacAXNativeElementIdentity]?
    let children: [MacAXNativeElementIdentity]?
    let front: [MacAXNativeElementIdentity]?

    static func members(_ element: AXUIElement, _ attribute: String, _ context: MacOperationContext) -> [MacAXNativeElementIdentity]? {
        let read: CFTypeRef?
        do { read = try MacAXAttributeRead.checkedRaw(element, attribute, context: context) } catch { return nil }
        guard let raw = read else { return [] }
        guard let elements = raw as? [AnyObject], elements.allSatisfy({ CFGetTypeID($0) == AXUIElementGetTypeID() }) else { return nil }
        return elements.map { MacAXNativeElementIdentity(element: $0 as! AXUIElement) }
    }

    static func sheets(on window: AXUIElement, _ context: MacOperationContext) -> [MacAXNativeElementIdentity]? {
        members(window, kAXChildrenAttribute, context).flatMap { attachments(among: $0, context)?.sheets }
    }

    static func attachments(among children: [MacAXNativeElementIdentity], _ context: MacOperationContext)
        -> (sheets: [MacAXNativeElementIdentity], popovers: [MacAXNativeElementIdentity])? {
        var sheets: [MacAXNativeElementIdentity] = [], popovers: [MacAXNativeElementIdentity] = []
        do {
            for child in children {
                let role = try MacAXAttributeRead.checkedRaw(child.element, kAXRoleAttribute, context: context) as? String
                if role == kAXSheetRole { sheets.append(child) }
                if role == "AXPopover" { popovers.append(child) }
            }
        } catch { return nil }
        return (sheets, popovers)
    }

    private static func isPopover(_ child: MacAXNativeElementIdentity, _ context: MacOperationContext) -> Bool {
        (try? MacAXAttributeRead.checkedRaw(child.element, kAXRoleAttribute, context: context)).flatMap { $0 as? String } == "AXPopover"
    }

    static func listed(_ pid: Int32, _ context: MacOperationContext) -> [MacAXNativeElementIdentity]? {
        guard !PersonOnlyWindows.isOwnProcess(pid) else { return nil }
        return MacAXExecutionLane.sync { members(AXUIElementCreateApplication(pid), kAXWindowsAttribute, context.with(\.evidence, nil)) }
    }

    static func front(_ pid: Int32, _ context: MacOperationContext) -> [MacAXNativeElementIdentity]? {
        guard !PersonOnlyWindows.isOwnProcess(pid) else { return nil }
        return MacAXExecutionLane.sync { current(kAXFocusedWindowAttribute, of: AXUIElementCreateApplication(pid), context.with(\.evidence, nil)) }
    }

    static func current(_ attribute: String, of app: AXUIElement, _ context: MacOperationContext) -> [MacAXNativeElementIdentity]? {
        if let held = context.seat?.answer(app, attribute, until: context.readsUntil) { return held.map { [MacAXNativeElementIdentity(element: $0)] } ?? [] }
        let read: CFTypeRef?
        do { read = try MacAXAttributeRead.checkedRaw(app, attribute, context: context) } catch { return nil }
        guard let raw = read else { return [] }
        guard CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return [MacAXNativeElementIdentity(element: raw as! AXUIElement)]
    }

    static func cameForward(_ pid: Int32, since front: [MacAXNativeElementIdentity]?, besides window: MacAXNativeElementIdentity?,
                            context: MacOperationContext) -> Change? {
        guard let front, let now = Self.front(pid, context)?.first, now != window, !front.contains(now) else { return nil }
        return .front
    }

    static func newWindow(_ pid: Int32, since listed: [MacAXNativeElementIdentity]?, known: [MacAXWindowRef], context: MacOperationContext) -> Bool? {
        guard let listed, let after = Self.listed(pid, context) else { return nil }
        let read = context.with(\.evidence, nil)
        return MacAXExecutionLane.sync { after.enumerated().contains { index, native in
            guard !listed.contains(native), !known.contains(where: { $0.identity.nativeWindow == native }),
                  let id = try? MacAXAttributeRead.copyWindowIdentity(native.element, pid: pid, index: index, context: read) else { return false }
            return id.role == kAXWindowRole && !id.attributeGaps.contains { $0.hasPrefix("AXSubrole:") }
                && !MacPerceptionCompiler.modalSubroles.contains(id.subrole ?? "")
        } }
    }

    static func standing(_ window: MacAXWindowIdentity?, context: MacOperationContext) -> MacAXNativeElementIdentity? {
        guard let window, let native = window.nativeWindow, !PersonOnlyWindows.isOwnProcess(window.pid),
              context.liveWindows.stands(native, until: context.readsUntil) else { return nil }
        return native
    }

    init?(_ window: MacAXWindowIdentity?, context: MacOperationContext) {
        guard let window, let native = Self.standing(window, context: context) else { return nil }
        self.window = window
        let context = context.with(\.evidence, nil)
        front = Self.front(window.pid, context)
        (sheets, children) = MacAXExecutionLane.sync {
            let children = Self.members(native.element, kAXChildrenAttribute, context)
            return (children.flatMap { Self.attachments(among: $0, context)?.sheets }, children)
        }
    }

    func change(context: MacOperationContext, observed: Self? = nil, removed: (MacAXNativeElementIdentity) -> Bool = { _ in true }) -> Change? {
        guard let native = window.nativeWindow else { return nil }
        if window.closed(context: context) == true { return .gone }
        let context = context.with(\.evidence, nil)
        return MacAXExecutionLane.sync {
            let seen = observed?.window.nativeWindow == native ? observed : nil
            if let sheets, let after = seen?.sheets ?? Self.sheets(on: native.element, context) {
                if sheets.contains(where: { !after.contains($0) && removed($0) }) { return .detached }
                if after.contains(where: { !sheets.contains($0) }) { return .attached }
            }
            if let children, let after = seen?.children ?? Self.members(native.element, kAXChildrenAttribute, context),
               after.contains(where: { !children.contains($0) && Self.isPopover($0, context) }) { return .popover }
            return Self.cameForward(window.pid, since: front, besides: native, context: context)
        }
    }

    static func holdsTitleButton(_ window: MacAXNativeElementIdentity?, x: Double?, y: Double?, context: MacOperationContext) -> Bool {
        guard let window, let point = MacPointerPosition(x: x ?? .nan, y: y ?? .nan) else { return false }
        let context = context.with(\.evidence, nil)
        return MacAXExecutionLane.sync {
            [kAXCloseButtonAttribute, kAXMinimizeButtonAttribute, kAXZoomButtonAttribute, "AXFullScreenButton"].contains { attribute in
                guard let button = MacAXAttributeRead.copyElement(window.element, attribute, context: context),
                      let frame = try? MacAXAttributeRead.checkedFrame(button, context: context) else { return false }
                return point.isInside(frame)
            }
        }
    }
}

public struct MacAXTextInput: Sendable, Equatable {
    public let target: MacAXActTarget
    public let value: String
    public let selection: NSRange

    public func inserting(_ text: String) -> String {
        (value as NSString).replacingCharacters(in: selection, with: text)
    }

    private var selectedWords: String { (value as NSString).substring(with: selection) }

    func editsWhatWasRead(_ read: MacAXTextInput) -> Bool {
        selection.length == 0 && read.selection.length == 0
            || selection == read.selection && selectedWords.utf16.elementsEqual(read.selectedWords.utf16)
    }
}

public protocol MacAXActSource: Sendable {
    func isTrusted() -> Bool
    func resolve(path: [Int], inAppPid pid: Int32, context: MacOperationContext) -> MacAXPidResolution
    func windows(pid: Int32, requireList: Bool, context: MacOperationContext) throws -> [MacAXWindowRef]
    func windowPresence(_ window: MacAXWindowRef, context: MacOperationContext) -> Bool?
    func resolve(path: [Int], inWindow window: MacAXWindowRef, readEnabled: Bool, context: MacOperationContext) -> MacAXPidResolution
    func uniqueTarget(role: String, label: String, labelSource: String, inWindow window: MacAXWindowRef, context: MacOperationContext) throws -> MacAXActTarget?
    func resolve(menuPath: [Int], inAppPid pid: Int32, titlePath: [String]?, context: MacOperationContext) -> MacAXPidResolution
    func closingButton(for target: MacAXActTarget, aimedAtSurface: Bool, context: MacOperationContext) -> MacAXClosingButton?
    func perform(_ target: MacAXActTarget, action: String, turn: Turn, context: MacOperationContext) -> MacAXActOutcome
    func setValue(_ target: MacAXActTarget, value: String, turn: Turn, context: MacOperationContext) -> MacAXActOutcome
    func setSelectedText(_ target: MacAXActTarget, text: String, over read: MacAXTextInput, turn: Turn, context: MacOperationContext) -> MacAXActOutcome
    func setSelectedTextRange(_ target: MacAXActTarget, range: NSRange, turn: Turn, context: MacOperationContext) -> MacAXActOutcome
    func isFocusedElement(_ target: MacAXActTarget, pid: Int32, context: MacOperationContext) -> Bool
    func focusedElement(pid: Int32, context: MacOperationContext) -> MacAXActTarget?
    func acceptsTextInput(_ target: MacAXActTarget, context: MacOperationContext) -> Bool
    func matchesTextInputTarget(_ focused: MacAXActTarget, target: MacAXActTarget, context: MacOperationContext) -> Bool
    func namesNoSecret(_ target: MacAXActTarget, context: MacOperationContext) -> Bool
    func elementAtPosition(x: Double, y: Double, pid: Int32, context: MacOperationContext) -> MacAXActTarget?
    func textInput(_ target: MacAXActTarget, context: MacOperationContext) -> MacAXTextInput?
    func menuShortcut(_ target: MacAXActTarget, context: MacOperationContext) -> (glyphs: String, chord: String)?
    func setFocused(_ target: MacAXActTarget, turn: Turn, context: MacOperationContext) -> MacAXActOutcome
    func focusedWindow(pid: Int32, context: MacOperationContext) -> MacAXWindowRef?
    func raise(_ window: MacAXWindowRef, context: MacOperationContext) async -> MacAXActOutcome
    var raiseDiagnostic: String? { get }
    func reread(_ target: MacAXActTarget, context: MacOperationContext) -> MacAXActTarget?
}

extension MacAXActSource {
    func keyWindow(pid: Int32, on window: MacAXWindowRef, context: MacOperationContext) -> MacAXWindowRef? {
        guard let focused = focusedWindow(pid: pid, context: context) else { return nil }
        guard focused.handle != window.handle, let sheet = focused.identity.nativeWindow, let own = window.identity.nativeWindow else { return focused }
        return MacAXExecutionLane.sync { MacWindowSurface.sheets(on: own.element, context) }?.contains(sheet) == true ? window : focused
    }
}

public extension MacAXActSource {
    func windows(pid: Int32, context: MacOperationContext) throws -> [MacAXWindowRef] {
        try windows(pid: pid, requireList: false, context: context)
    }

    func resolve(path: [Int], inWindow window: MacAXWindowRef, context: MacOperationContext) -> MacAXPidResolution {
        resolve(path: path, inWindow: window, readEnabled: true, context: context)
    }
}

public func defaultMacAXActSource() -> any MacAXActSource {
    return SystemMacAXActSource()
}
