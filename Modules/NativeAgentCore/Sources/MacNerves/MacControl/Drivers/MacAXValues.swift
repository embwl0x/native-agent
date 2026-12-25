import CoreFoundation
import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import ApplicationServices
import AppKit
import DeskCore
import CoreGraphics
import UserNotifications
import SenseCore
import os
import CoreText
import ScreenCaptureKit
// Blueprint: | `MacAXValues.swift` | AX identity, whether a window still holds the document it was seen with (`holds`: the same one, or the first file of one that had none, as it was saved here or under the name its title showed), geometry, bounded read evidence, shared window inventory and the one order that names an app's window: focused, main, first |
public struct MacAXFrame: Sendable, Hashable {
    public let x: Double
    public let y: Double
    public let w: Double
    public let h: Double
    public init(x: Double, y: Double, w: Double, h: Double) {
        self.x = x
        self.y = y
        self.w = w
        self.h = h
    }
    init(_ rect: CGRect) { self.init(x: rect.minX, y: rect.minY, w: rect.width, h: rect.height) }
    var rect: CGRect { CGRect(x: x, y: y, width: w, height: h) }
    public func toJSON() -> JSONValue {
        .object([
            "x": .double(x),
            "y": .double(y),
            "w": .double(w),
            "h": .double(h),
        ])
    }
}
public struct MacAXAttributes: Sendable, Equatable {
    public let role: String
    public let subrole: String?
    public let title: String?
    public let value: String?
    public let enabled: Bool?
    public let selected: Bool?
    public let frame: MacAXFrame?
    public let actions: [String]
    public let actionsUnreadable: String?
    public let attributeGaps: [String]
    public let labelUnreadable: Bool
    public let placeholder: String?
    public let selectionRange: NSRange?
    public let state: String?
    public let liveRegion: Bool
    public let valueIsHelp: Bool
    public let titleIsHelp: Bool
    public let displayTitle: String?
    var listRead: MacAXAttributeRead.ListRead?
    var queryFields: [String: JSONValue]?
    var address: String?
    public let listSummary: String?
    public let isHiddenMenuItem: Bool
    public let menuCommandKey: String?
    public init(
        role: String,
        subrole: String? = nil,
        title: String? = nil,
        value: String? = nil,
        enabled: Bool? = nil,
        selected: Bool? = nil,
        frame: MacAXFrame? = nil,
        actions: [String] = [],
        actionsUnreadable: String? = nil,
        placeholder: String? = nil,
        selectionRange: NSRange? = nil,
        state: String? = nil,
        liveRegion: Bool = false,
        valueIsHelp: Bool = false,
        titleIsHelp: Bool = false,
        displayTitle: String? = nil,
        listSummary: String? = nil,
        isHiddenMenuItem: Bool = false,
        menuCommandKey: String? = nil,
        attributeGaps: [String] = [],
        labelUnreadable: Bool = false
    ) {
        self.placeholder = placeholder
        self.selectionRange = selectionRange
        self.state = state
        self.liveRegion = liveRegion
        self.valueIsHelp = valueIsHelp
        self.titleIsHelp = titleIsHelp
        self.displayTitle = displayTitle
        self.listSummary = listSummary
        self.isHiddenMenuItem = isHiddenMenuItem
        self.menuCommandKey = menuCommandKey
        self.role = role
        self.subrole = subrole
        self.title = title
        self.value = value
        self.enabled = enabled
        self.selected = selected
        self.frame = frame
        self.actions = actions
        self.actionsUnreadable = actionsUnreadable
        self.attributeGaps = attributeGaps
        self.labelUnreadable = labelUnreadable
    }
}
public struct MacAXNode: Sendable, Equatable {
    public let attributes: MacAXAttributes
    public let path: [Int]
    package let element: MacAXElementRef?
    public init(attributes: MacAXAttributes, path: [Int], element: MacAXElementRef? = nil) {
        self.attributes = attributes
        self.path = path
        self.element = element
    }
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.attributes == rhs.attributes && lhs.path == rhs.path
    }
}
public struct MacAXAppInfo: Sendable, Equatable {
    public let name: String
    public let bundleIdentifier: String?
    public let processIdentifier: Int32
    public let isDockApp: Bool
    public init(name: String, bundleIdentifier: String?, processIdentifier: Int32, isDockApp: Bool) {
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.processIdentifier = processIdentifier
        self.isDockApp = isDockApp
    }
    public func toJSON() -> JSONValue {
        .object([
            "name": .string(name),
            "bundle_id": bundleIdentifier.map { .string($0) } ?? .null,
            "pid": .int(Int64(processIdentifier)),
            "dock_app": .bool(isDockApp),
        ])
    }
}
public struct MacAXWindowIdentity: Sendable, Equatable {
    public let pid: Int32
    public let index: Int?
    public let role: String
    public let subrole: String?
    public let title: String?
    public let frame: MacAXFrame?
    public let attributeGaps: [String]
    package var document: String? = nil
    package var nativeWindow: MacAXNativeElementIdentity?
    var number: Int? { nativeWindow.flatMap(MacSeat.number) }
    package func retaining(_ window: AXUIElement) -> Self {
        var identity = self
        identity.nativeWindow = MacAXNativeElementIdentity(element: window)
        return identity
    }
    func closed(context: MacOperationContext) -> Bool? {
        nativeWindow.map { !context.liveWindows.stands($0, until: context.readsUntil) }
    }
    func retainingWindow(_ ref: MacAXElementRef, in source: any MacAXElementSource, context: MacOperationContext) -> Self {
        if let source = source as? SystemMacAXElementSource, let window = source.element(ref) {
            var identity = retaining(window)
            identity.document = MacAXExecutionLane.sync { try? Self.readDocument(window, context: context) }
            return identity
        }
        return self
    }
    public init(
        pid: Int32,
        index: Int?,
        role: String,
        subrole: String? = nil,
        title: String? = nil,
        frame: MacAXFrame? = nil,
        attributeGaps: [String] = []
    ) {
        self.pid = pid
        self.index = index
        self.role = role
        self.subrole = subrole
        self.title = title
        self.frame = frame
        self.attributeGaps = attributeGaps
    }
    struct Focus: Sendable, Equatable {
        let window: MacAXNativeElementIdentity?
        let element: MacAXNativeElementIdentity?

        static func read(pid: Int32, context: MacOperationContext) -> Focus? {
            MacAXExecutionLane.sync {
                try? MacAXAttributeRead.checked(context: context) { context in
                    let app = AXUIElementCreateApplication(pid)
                    return Focus(
                        window: MacAXWindowInventory.current(of: app, context: context).map(MacAXNativeElementIdentity.init(element:)),
                        element: MacAXAttributeRead.copyElement(app, kAXFocusedUIElementAttribute, context: context)
                            .map(MacAXNativeElementIdentity.init(element:))
                    )
                }
            }
        }
    }

    static func readDocument(_ window: AXUIElement, context: MacOperationContext) throws -> String? {
        let keys = [kAXDocumentAttribute, kAXFilenameAttribute]
        let values = try MacAXAttributeRead.checkedBatch(window, keys, context: context)
        var label: String?
        for key in keys {
            guard let raw = try values[key] else { continue }
            guard let name = MacWindowPage.address(raw) else {
                throw MacAccessibilityReader.NativeReadFailure(detail: "Accessibility returned an invalid document address.")
            }
            if name.hasPrefix("/") || URL(string: name)?.scheme != nil { return name }
            if label == nil, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { label = name }
        }
        return label
    }

    static func file(of window: AXUIElement, context: MacOperationContext) throws -> URL? {
        guard let name = try readDocument(window, context: context) else { return nil }
        if name.hasPrefix("/") { return URL(fileURLWithPath: name) }
        guard let file = URL(string: name), file.isFileURL, file.path.hasPrefix("/") else { return nil }
        return file
    }

    func isCurrent(context: MacOperationContext) -> Bool {
        guard let element = nativeWindow?.element, let frame else { return false }
        return MacAXExecutionLane.sync {
            do {
                return try MacAXAttributeRead.checkedFrame(element, context: context) == frame
                    && holdsDocument(context: context)
            } catch { return false }
        }
    }

    func holdsDocument(context: MacOperationContext) -> Bool {
        guard let element = nativeWindow?.element else { return false }
        return MacAXExecutionLane.sync {
            do {
                let now = try Self.readDocument(element, context: context)
                return holds(now, savedAs: context.actWindow?.nativeWindow == nativeWindow ? context.seat?.savedAs : nil)
            } catch { return false }
        }
    }

    func holdsWindow(_ other: Self?, savedAs: URL? = nil) -> Bool {
        guard let other, let nativeWindow, nativeWindow == other.nativeWindow else { return false }
        return holds(other.document, savedAs: savedAs)
    }

    func holds(_ now: String?, savedAs: URL? = nil) -> Bool {
        if now == document { return true }
        guard document == nil, let file = now.flatMap({ $0.hasPrefix("/") ? URL(filePath: $0) : URL(string: $0) }) else { return false }
        guard file.isFileURL else { return false }
        if let savedAs { return NativeAgentWorkspaceRoot.canonicalFileURL(file) == savedAs }
        if file.pathComponents.contains("Autosave Information") { return true }
        guard let title = MacWindowThing.documentTitle(title) else { return false }
        return [file.lastPathComponent, file.deletingPathExtension().lastPathComponent].contains(title)
    }

    public static let rectTolerance = 2.0
    static func rectsMatch(_ lhs: MacAXFrame?, _ rhs: MacAXFrame?) -> Bool {
        guard let lhs, let rhs else { return false }
        return abs(lhs.x - rhs.x) <= rectTolerance
            && abs(lhs.y - rhs.y) <= rectTolerance
            && abs(lhs.w - rhs.w) <= rectTolerance
            && abs(lhs.h - rhs.h) <= rectTolerance
    }
    public func score(against candidate: MacAXWindowIdentity) -> Int? {
        guard candidate.pid == pid else { return nil }
        guard candidate.role == role else { return nil }
        if let subrole, let other = candidate.subrole, subrole != other { return nil }
        let titleContradicts = title != nil && candidate.title != nil && title != candidate.title
        let rectContradicts = frame != nil && candidate.frame != nil
            && !Self.rectsMatch(frame, candidate.frame)
        if titleContradicts && rectContradicts { return nil }
        var score = 0
        if let title, let other = candidate.title, title == other { score += 4 }
        if Self.rectsMatch(frame, candidate.frame) { score += 3 }
        if let index, let other = candidate.index, index == other { score += 1 }
        return score
    }
    static let decisiveScore = 3
    public enum Match<Handle>: Sendable where Handle: Sendable {
        case matched(Handle, reason: String)
        case gone
        case ambiguous(String)
    }
    public static func match<Handle: Sendable>(
        _ identity: MacAXWindowIdentity,
        among candidates: [(handle: Handle, identity: MacAXWindowIdentity)]
    ) -> Match<Handle> {
        if let native = identity.nativeWindow {
            guard let candidate = candidates.first(where: {
                $0.identity.pid == identity.pid && $0.identity.nativeWindow == native
            }) else { return .gone }
            return .matched(candidate.handle, reason: "captured_native_window")
        }
        var scored: [(handle: Handle, score: Int)] = []
        for candidate in candidates {
            guard let score = identity.score(against: candidate.identity) else { continue }
            scored.append((candidate.handle, score))
        }
        guard !scored.isEmpty else { return .gone }
        if scored.count == 1 {
            return .matched(
                scored[0].handle,
                reason: candidates.count == 1 ? "sole_window" : "only_surviving_candidate"
            )
        }
        scored.sort { $0.score > $1.score }
        let best = scored[0]
        guard best.score >= decisiveScore else {
            return .gone
        }
        if scored.count > 1, scored[1].score == best.score {
            return .ambiguous("\(scored.filter { $0.score == best.score }.count)_windows_match_equally")
        }
        return .matched(best.handle, reason: best.score >= decisiveScore + 4 ? "title_and_rect" : "title_or_rect")
    }
    public func toJSON() -> JSONValue {
        var object: [String: JSONValue] = [
            "pid": .int(Int64(pid)),
            "index": index.map { .int(Int64($0)) } ?? .null,
            "role": .string(role),
        ]
        if let number { object["number"] = .int(Int64(number)) }
        if let subrole { object["subrole"] = .string(subrole) }
        if let title {
            object["title"] = MacScreenViewTextRedaction.redactedLegendString(
                title,
                valueChars: MacAXLimits.hardValueChars
            )
        }
        if let frame { object["frame"] = frame.toJSON() }
        if !attributeGaps.isEmpty { object["attribute_gaps"] = .array(attributeGaps.map(JSONValue.string)) }
        return .object(object)
    }
}
package struct MacAXNativeElementIdentity: @unchecked Sendable, Equatable {
    let element: AXUIElement
    package static func == (lhs: Self, rhs: Self) -> Bool { CFEqual(lhs.element, rhs.element) }
}
public struct MacAXWindowHandle: Sendable {
    public let ref: MacAXElementRef
    public let identity: MacAXWindowIdentity
    public init(ref: MacAXElementRef, identity: MacAXWindowIdentity) {
        self.ref = ref
        self.identity = identity
    }
}
public struct MacAXLimits: Sendable, Equatable {

    static let readSeconds: TimeInterval = 5
    public static let hardMaxNodes = 400
    public static let hardMaxDepth = 12
    public static let hardValueChars = 200
    public private(set) var maxNodes: Int
    public private(set) var maxDepth: Int
    public let valueChars: Int
    public init(
        maxNodes: Int = MacAXLimits.hardMaxNodes,
        maxDepth: Int = MacAXLimits.hardMaxDepth,
        valueChars: Int = MacAXLimits.hardValueChars
    ) {
        self.maxNodes = max(1, min(maxNodes, MacAXLimits.hardMaxNodes))
        self.maxDepth = max(1, min(maxDepth, MacAXLimits.hardMaxDepth))
        self.valueChars = max(1, min(valueChars, MacAXLimits.hardValueChars))
    }
    public static let deepPageMaxNodes = 1_200
    public static let deepPageMaxDepth = 64
    public static let deepPage: MacAXLimits = {
        var limits = MacAXLimits()
        limits.maxNodes = deepPageMaxNodes
        limits.maxDepth = deepPageMaxDepth
        return limits
    }()
    public static let whole: MacAXLimits = {
        var limits = MacAXLimits()
        limits.maxNodes = .max
        limits.maxDepth = .max
        return limits
    }()
    static let document: MacAXLimits = {
        var limits = MacAXLimits()
        limits.maxNodes = MacDocumentRead.maxNodesPerFrame
        limits.maxDepth = MacDocumentRead.maxDepthPerFrame
        return limits
    }()
}
public struct MacAXTreeSnapshot: Sendable, Equatable {
    public let nodes: [MacAXNode]
    public let truncated: Bool
    public let truncationReasons: [String]
    public let skippedAtLeast: Int
    public let readFailures: [String]
    func rebased(at path: [Int], ancestors: [MacAXNode] = []) -> Self {
        guard !path.isEmpty else { return self }
        let descendants = nodes.map { MacAXNode(attributes: $0.attributes, path: path + $0.path, element: $0.element) }
        return Self(nodes: ancestors + descendants, truncated: truncated, truncationReasons: truncationReasons,
            skippedAtLeast: skippedAtLeast, readFailures: readFailures)
    }

    var readGapsJSON: [String: JSONValue] {
        var controls = 0, actions = 0, gaps = 0, withheld = 0, optional = 0
        var firstAction: String?, firstGap: String?, firstWithheld: String?
        for node in nodes {
            let attributes = node.attributes
            let errors = attributes.attributeGaps
            if let failure = attributes.actionsUnreadable {
                actions += 1
                firstAction = firstAction ?? failure
            }
            gaps += errors.count
            firstGap = firstGap ?? errors.first
            let withholds = attributes.labelUnreadable || attributes.enabled == nil && errors.contains { $0.hasPrefix("AXEnabled:") }
            if withholds {
                withheld += 1
                firstWithheld = firstWithheld ?? errors.first
            } else { optional += errors.count }
            if withholds || attributes.actionsUnreadable != nil,
               MacPerceptionCompiler.controlRoles.contains(attributes.role) || MacPerceptionCompiler.isInteractive(attributes) { controls += 1 }
        }
        return ["controls_unreadable_count": .int(Int64(controls)),
                "actions_unreadable_count": .int(Int64(actions)),
                "actions_unreadable_first_error": firstAction.map(JSONValue.string) ?? .null,
                "attribute_gaps_count": .int(Int64(gaps)),
                "attribute_gaps_first_error": firstGap.map(JSONValue.string) ?? .null,
                "attribute_gaps_withholding_count": .int(Int64(withheld)),
                "attribute_gaps_withholding_first_error": firstWithheld.map(JSONValue.string) ?? .null,
                "attribute_gaps_optional_count": .int(Int64(optional))]
    }
    func readGapsJSON(including additionalNodes: [MacAXNode], source: any MacAXElementSource) -> [String: JSONValue] {
        var combined = nodes
        for node in additionalNodes {
            if let ref = node.element, let index = combined.firstIndex(where: {
                $0.element.map { source.sameElement($0, ref) } == true
            }) {
                combined[index] = node
            } else {
                combined.append(node)
            }
        }
        return MacAXTreeSnapshot(nodes: combined, truncated: truncated,
            truncationReasons: truncationReasons, skippedAtLeast: skippedAtLeast,
            readFailures: readFailures).readGapsJSON
    }
    public init(
        nodes: [MacAXNode],
        truncated: Bool,
        truncationReasons: [String],
        skippedAtLeast: Int,
        readFailures: [String] = []
    ) {
        self.nodes = nodes
        self.truncated = truncated
        self.truncationReasons = truncationReasons
        self.skippedAtLeast = skippedAtLeast
        self.readFailures = readFailures
    }
}
public struct MacAXElementRef: Sendable, Hashable {
    public let id: Int
    public init(id: Int) { self.id = id }
}
enum MacAXWindowInventory {
    static func current(of app: AXUIElement, prepare: (AXUIElement) -> AXUIElement = { $0 }, context: MacOperationContext) -> AXUIElement? {
        for attribute in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            if let window = MacAXAttributeRead.copyElement(app, attribute, context: context).map(prepare),
               SystemMacAXElementSource.isWindow(window, context: context) { return window }
        }
        return MacAXAttributeRead.copyElementArray(app, kAXWindowsAttribute, context: context).map(prepare)
            .first { SystemMacAXElementSource.isWindow($0, context: context) }
    }

    static func read(pid: Int32, requireList: Bool = false, context: MacOperationContext) -> [AXUIElement] {
        let appElement = AXUIElementCreateApplication(pid)
        return union(
            listed: MacAXAttributeRead.copyElementArray(appElement, kAXWindowsAttribute, requireValue: requireList, context: context),
            focused: MacAXAttributeRead.copyElement(appElement, kAXFocusedWindowAttribute, context: context),
            main: MacAXAttributeRead.copyElement(appElement, kAXMainWindowAttribute, context: context),
            equal: { CFEqual($0, $1) }
        )
    }

    static func union<Element>(
        listed: [Element],
        focused: Element?,
        main: Element?,
        equal: (Element, Element) -> Bool
    ) -> [Element] {
        var inventory: [Element] = []
        for candidate in listed {
            if !inventory.contains(where: { equal($0, candidate) }) {
                inventory.append(candidate)
            }
        }
        if let focused, !inventory.contains(where: { equal($0, focused) }) {
            inventory.append(focused)
        }
        if let main, !inventory.contains(where: { equal($0, main) }) {
            inventory.append(main)
        }
        return inventory
    }
}
