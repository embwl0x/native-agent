import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import ApplicationServices
import CoreGraphics
import AppKit
import Carbon
import NativeAgentShared
// Blueprint: | `MacAXActSource.swift` | AX targets retain stage, cause and remedy; window identity and URL evidence stay exact |

/// Opaque handles remain source-owned; callers must not interpret them.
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

    /// - Parameter redactingValue: replace written values with count and digest before receipts, traces, operation storage or approval sync.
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
    /// Sources without detailed evidence cannot claim a failure preceded emission.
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
    }
    let window: MacAXWindowIdentity
    let sheets: [MacAXNativeElementIdentity]?
    let parent: MacAXNativeElementIdentity?

    private static func members(_ element: AXUIElement, _ attribute: String, _ context: MacOperationContext) -> [MacAXNativeElementIdentity]? {
        guard let raw = try? MacAXAttributeRead.checkedRaw(element, attribute, context: context), let elements = raw as? [AnyObject],
              elements.allSatisfy({ CFGetTypeID($0) == AXUIElementGetTypeID() }) else { return nil }
        return elements.map { MacAXNativeElementIdentity(element: $0 as! AXUIElement) }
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
        (sheets, parent) = MacAXExecutionLane.sync {
            let sheets = Self.members(native.element, "AXSheets", context)
            guard window.role == kAXSheetRole || MacPerceptionCompiler.modalSubroles.contains(window.subrole ?? ""),
                  let parent = MacAXAttributeRead.copyElement(native.element, kAXParentAttribute, context: context),
                  Self.members(parent, "AXSheets", context)?.contains(native) == true else { return (sheets, nil) }
            return (sheets, MacAXNativeElementIdentity(element: parent))
        }
    }

    func change(context: MacOperationContext, observed: Self? = nil, removed: (MacAXNativeElementIdentity) -> Bool = { _ in true }) -> Change? {
        guard let native = window.nativeWindow else { return nil }
        if window.closed == true { return .gone }
        let context = context.with(\.evidence, nil)
        return MacAXExecutionLane.sync {
            if let parent, Self.members(parent.element, "AXSheets", context)?.contains(native) == false { return .gone }
            let after = observed?.window.nativeWindow == native ? observed?.sheets : Self.members(native.element, "AXSheets", context)
            guard let sheets, let after else { return nil }
            if sheets.contains(where: { !after.contains($0) && removed($0) }) { return .detached }
            return after.contains(where: { !sheets.contains($0) }) ? .attached : nil
        }
    }
}

/// The live editor's insertion range uses UTF-16 offsets, as AX does.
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
    /// Resolve in the captured process so a focus change cannot select another app.
    func resolve(path: [Int], inAppPid pid: Int32, context: MacOperationContext) -> MacAXPidResolution
    func windows(pid: Int32, context: MacOperationContext) throws -> [MacAXWindowRef]
    /// Exact presence in the owning process's window inventory. Nil is an unreadable inventory, never evidence that a window was removed.
    func windowPresence(_ window: MacAXWindowRef, context: MacOperationContext) -> Bool?
    /// Resolve from the captured window; current focus may belong to another window.
    func resolve(path: [Int], inWindow window: MacAXWindowRef, readEnabled: Bool, context: MacOperationContext) -> MacAXPidResolution
    /// A stale child path cannot prove uniqueness after relayout. Incomplete reads throw their cause; nil establishes no unique target.
    func uniqueTarget(role: String, label: String, labelSource: String, inWindow window: MacAXWindowRef, context: MacOperationContext) throws -> MacAXActTarget?
    /// Resolve directly from AXMenuBar; window-relative paths cannot address menu items. Unavailable sources report `.appGone`.
    func resolve(menuPath: [Int], inAppPid pid: Int32, titlePath: [String]?, context: MacOperationContext) -> MacAXPidResolution
    func perform(_ target: MacAXActTarget, action: String, turn: Turn, context: MacOperationContext) -> MacAXActOutcome
    func setValue(_ target: MacAXActTarget, value: String, turn: Turn, context: MacOperationContext) -> MacAXActOutcome
    /// Insert AXSelectedText at the element's insertion point, including a background editor; unavailable sources report `.unsupported`.
    func setSelectedText(_ target: MacAXActTarget, text: String, turn: Turn, context: MacOperationContext) -> MacAXActOutcome
    /// AX selection offsets use UTF-16, not Swift character indices.
    func setSelectedTextRange(_ target: MacAXActTarget, range: NSRange, turn: Turn, context: MacOperationContext) -> MacAXActOutcome
    /// Keystrokes require the target or its descendant to own AX focus; unknown focus grants no admission.
    func isFocusedElement(_ target: MacAXActTarget, pid: Int32, context: MacOperationContext) -> Bool
    func focusedElement(pid: Int32, context: MacOperationContext) -> MacAXActTarget?
    func acceptsTextInput(_ target: MacAXActTarget, context: MacOperationContext) -> Bool
    func matchesTextInputTarget(_ focused: MacAXActTarget, target: MacAXActTarget, context: MacOperationContext) -> Bool
    /// Hit-test inside the named app before clicking so a point cannot target another process.
    func elementAtPosition(x: Double, y: Double, pid: Int32, context: MacOperationContext) -> MacAXActTarget?
    func textInput(_ target: MacAXActTarget, context: MacOperationContext) -> MacAXTextInput?
    func url(of target: MacAXActTarget, context: MacOperationContext) throws -> URL?
    func menuShortcut(_ target: MacAXActTarget, context: MacOperationContext) -> (glyphs: String, chord: String)?
    /// Keystroke typing focuses through AXFocused, never an activating AXPress.
    func setFocused(_ target: MacAXActTarget, turn: Turn, context: MacOperationContext) -> MacAXActOutcome
    /// The app's focused window, or nil when unknown; unknown is never evidence that synthesized input will reach the named window.
    func focusedWindow(pid: Int32, context: MacOperationContext) -> MacAXWindowRef?
    /// Raise the exact window and activate its app; either operation alone can leave a different window key.
    func raise(_ window: MacAXWindowRef, context: MacOperationContext) async -> MacAXActOutcome
    var raiseDiagnostic: String? { get }
    func reread(_ target: MacAXActTarget, context: MacOperationContext) -> MacAXActTarget?
}

public extension MacAXActSource {
    func resolve(path: [Int], inWindow window: MacAXWindowRef, context: MacOperationContext) -> MacAXPidResolution {
        resolve(path: path, inWindow: window, readEnabled: true, context: context)
    }
}

public func defaultMacAXActSource() -> any MacAXActSource {
    return SystemMacAXActSource()
}
