import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import ApplicationServices
import CoreGraphics
import AppKit
import Carbon
import NativeAgentShared
// Blueprint: | `MacAXActSource.swift` | AX targets retain stage, cause and remedy; window identity and URL evidence stay exact; a window's title, minimizing, full screen, move or size changing is an effect a key or a click on the window's own title-bar buttons can show |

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
        case performed, unsupported, failed, invalidTarget
        case unverified
    }
    public let status: Status
    public let emissionAttempted: Bool
    public let cause: String?
    public let nativeCode: Int?
    public let remedy: JSONValue?
    public var rawValue: String { status.rawValue }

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
    public static let failed = Self(status: .failed, emissionAttempted: true,
        cause: "The AX result is unavailable; inspect the affected app before another action.")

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
        case attached = "A sheet opened on the target window."
        case detached = "A sheet detached from the target window."
        case gone = "The target window closed or detached from its parent."
        case popover = "A popover opened."
    }
    let window: MacAXWindowIdentity
    let sheets: [MacAXNativeElementIdentity]?
    let children: [MacAXNativeElementIdentity]?
    let parent: MacAXNativeElementIdentity?
    let minimized: Bool?
    let fullScreen: Bool?
    let titleButtons: [MacAXFrame]

    private static func members(_ element: AXUIElement, _ attribute: String, _ context: MacOperationContext) -> [MacAXNativeElementIdentity]? {
        let read: CFTypeRef?
        do { read = try MacAXAttributeRead.checkedRaw(element, attribute, context: context) } catch { return nil }
        guard let raw = read else { return [] }
        guard let elements = raw as? [AnyObject], elements.allSatisfy({ CFGetTypeID($0) == AXUIElementGetTypeID() }) else { return nil }
        return elements.map { MacAXNativeElementIdentity(element: $0 as! AXUIElement) }
    }

    private static func isPopover(_ child: MacAXNativeElementIdentity, _ context: MacOperationContext) -> Bool {
        (try? MacAXAttributeRead.checkedRaw(child.element, kAXRoleAttribute, context: context)).flatMap { $0 as? String } == "AXPopover"
    }

    static func listed(_ pid: Int32, _ context: MacOperationContext) -> [MacAXNativeElementIdentity]? {
        guard !PersonOnlyWindows.isOwnProcess(pid) else { return nil }
        return MacAXExecutionLane.sync { members(AXUIElementCreateApplication(pid), kAXWindowsAttribute, context.with(\.evidence, nil)) }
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

    init?(_ window: MacAXWindowIdentity?, context: MacOperationContext) {
        guard let window, let native = window.nativeWindow, !PersonOnlyWindows.isOwnProcess(window.pid) else { return nil }
        self.window = window
        let context = context.with(\.evidence, nil)
        titleButtons = MacAXExecutionLane.sync {
            [kAXCloseButtonAttribute, kAXMinimizeButtonAttribute, kAXZoomButtonAttribute, "AXFullScreenButton"].compactMap { attribute in
                MacAXAttributeRead.copyElement(native.element, attribute, context: context).flatMap { try? MacAXAttributeRead.checkedFrame($0, context: context) }
            }
        }
        (sheets, children, parent, minimized, fullScreen) = MacAXExecutionLane.sync {
            let sheets = Self.members(native.element, "AXSheets", context), children = Self.members(native.element, kAXChildrenAttribute, context)
            let minimized = MacAXAttributeRead.copyRaw(native.element, kAXMinimizedAttribute, context: context) as? Bool
            let fullScreen = MacAXAttributeRead.copyRaw(native.element, "AXFullScreen", context: context) as? Bool
            guard window.role == kAXSheetRole || MacPerceptionCompiler.modalSubroles.contains(window.subrole ?? ""),
                  let parent = MacAXAttributeRead.copyElement(native.element, kAXParentAttribute, context: context),
                  Self.members(parent, "AXSheets", context)?.contains(native) == true else { return (sheets, children, nil, minimized, fullScreen) }
            return (sheets, children, MacAXNativeElementIdentity(element: parent), minimized, fullScreen)
        }
    }

    func change(context: MacOperationContext, observed: Self? = nil, removed: (MacAXNativeElementIdentity) -> Bool = { _ in true }) -> Change? {
        guard let native = window.nativeWindow else { return nil }
        if window.closed == true { return .gone }
        let context = context.with(\.evidence, nil)
        return MacAXExecutionLane.sync {
            if let parent, Self.members(parent.element, "AXSheets", context)?.contains(native) == false { return .gone }
            let seen = observed?.window.nativeWindow == native ? observed : nil
            if let sheets, let after = seen?.sheets ?? Self.members(native.element, "AXSheets", context) {
                if sheets.contains(where: { !after.contains($0) && removed($0) }) { return .detached }
                if after.contains(where: { !sheets.contains($0) }) { return .attached }
            }
            guard let children, let after = seen?.children ?? Self.members(native.element, kAXChildrenAttribute, context) else { return nil }
            return after.contains(where: { !children.contains($0) && Self.isPopover($0, context) }) ? .popover : nil
        }
    }

    func holdsTitleButton(x: Double?, y: Double?) -> Bool {
        guard let point = MacPointerPosition(x: x ?? .nan, y: y ?? .nan) else { return false }
        return titleButtons.contains { point.isInside($0) }
    }

    func reshaped(context: MacOperationContext) -> String? {
        guard let native = window.nativeWindow, window.closed != true else { return nil }
        let context = context.with(\.evidence, nil)
        return MacAXExecutionLane.sync {
            let element = native.element
            if minimized == false, MacAXAttributeRead.copyRaw(element, kAXMinimizedAttribute, context: context) as? Bool == true {
                return "The window is minimized now."
            }
            if let fullScreen, let now = MacAXAttributeRead.copyRaw(element, "AXFullScreen", context: context) as? Bool, now != fullScreen {
                return now ? "The window entered full screen." : "The window left full screen."
            }
            if let before = window.title, let now = MacAXAttributeRead.copyRaw(element, kAXTitleAttribute, context: context) as? String,
               !now.isEmpty, now != before {
                return "The window's title changed to \"\(now)\"."
            }
            guard let before = window.frame, let now = try? MacAXAttributeRead.checkedFrame(element, context: context),
                  !MacAXWindowIdentity.rectsMatch(before, now) else { return nil }
            let tolerance = MacAXWindowIdentity.rectTolerance
            return abs(before.w - now.w) <= tolerance && abs(before.h - now.h) <= tolerance
                ? "The window moved to (\(Int(now.x)), \(Int(now.y)))."
                : "The window is now \(Int(now.w))×\(Int(now.h)) at (\(Int(now.x)), \(Int(now.y)))."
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
}

public protocol MacAXActSource: Sendable {
    func isTrusted() -> Bool
    func resolve(path: [Int], inAppPid pid: Int32, context: MacOperationContext) -> MacAXPidResolution
    func windows(pid: Int32, requireList: Bool, context: MacOperationContext) throws -> [MacAXWindowRef]
    func windowPresence(_ window: MacAXWindowRef, context: MacOperationContext) -> Bool?
    func resolve(path: [Int], inWindow window: MacAXWindowRef, readEnabled: Bool, context: MacOperationContext) -> MacAXPidResolution
    func uniqueTarget(role: String, label: String, labelSource: String, inWindow window: MacAXWindowRef, context: MacOperationContext) throws -> MacAXActTarget?
    func resolve(menuPath: [Int], inAppPid pid: Int32, titlePath: [String]?, context: MacOperationContext) -> MacAXPidResolution
    func perform(_ target: MacAXActTarget, action: String, turn: Turn, context: MacOperationContext) -> MacAXActOutcome
    func setValue(_ target: MacAXActTarget, value: String, turn: Turn, context: MacOperationContext) -> MacAXActOutcome
    func setSelectedText(_ target: MacAXActTarget, text: String, turn: Turn, context: MacOperationContext) -> MacAXActOutcome
    func setSelectedTextRange(_ target: MacAXActTarget, range: NSRange, turn: Turn, context: MacOperationContext) -> MacAXActOutcome
    func isFocusedElement(_ target: MacAXActTarget, pid: Int32, context: MacOperationContext) -> Bool
    func focusedElement(pid: Int32, context: MacOperationContext) -> MacAXActTarget?
    func acceptsTextInput(_ target: MacAXActTarget, context: MacOperationContext) -> Bool
    func matchesTextInputTarget(_ focused: MacAXActTarget, target: MacAXActTarget, context: MacOperationContext) -> Bool
    func elementAtPosition(x: Double, y: Double, pid: Int32, context: MacOperationContext) -> MacAXActTarget?
    func textInput(_ target: MacAXActTarget, context: MacOperationContext) -> MacAXTextInput?
    func url(of target: MacAXActTarget, context: MacOperationContext) throws -> URL?
    func menuShortcut(_ target: MacAXActTarget, context: MacOperationContext) -> (glyphs: String, chord: String)?
    func setFocused(_ target: MacAXActTarget, turn: Turn, context: MacOperationContext) -> MacAXActOutcome
    func focusedWindow(pid: Int32, context: MacOperationContext) -> MacAXWindowRef?
    func raise(_ window: MacAXWindowRef, context: MacOperationContext) async -> MacAXActOutcome
    var raiseDiagnostic: String? { get }
    func reread(_ target: MacAXActTarget, context: MacOperationContext) -> MacAXActTarget?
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
