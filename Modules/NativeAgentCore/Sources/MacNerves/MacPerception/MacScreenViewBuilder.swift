import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import DeskCore
import CoreGraphics
import CoreText
import ScreenCaptureKit
import AppKit
import ApplicationServices
import UserNotifications
import os
// Blueprint: | `MacScreenViewBuilder.swift` | View and mark construction from captured geometry and accessibility |
public enum MacScreenViewBuilder {
    public static let hardMaxMarks = 60
    public static let hardMaxImageBytes = 600_000
    public static let hardMaxTextItems = 80
    public static let visualSurfaceRoles: Set<String> = ["AXImage", "AXCanvas"]
    private static let minimumVisualSurfaceAreaFraction = 0.03
    public static func visualSurfaces(
        nodes: [MacAXNode],
        geometry: MacScreenViewGeometry
    ) -> [MacAXFrame] {
        let captureArea = geometry.bounds.w * geometry.bounds.h
        guard captureArea > 0 else { return [] }
        let found = nodes.compactMap { node -> MacAXFrame? in
            let emptyWebSurface = node.attributes.role == "AXWebArea"
                && !nodes.contains { child in
                    guard child.path.count > node.path.count,
                          child.path.starts(with: node.path) else { return false }
                    let attributes = child.attributes
                    if !attributes.actions.isEmpty || clickableRoles.contains(attributes.role) {
                        return true
                    }
                    return ["AXStaticText", "AXHeading"].contains(attributes.role)
                        && [attributes.title, attributes.value].compactMap { $0 }
                            .contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                }
            guard visualSurfaceRoles.contains(node.attributes.role) || emptyWebSurface,
                  let frame = node.attributes.frame,
                  let visible = clipped(frame, to: geometry),
                  visible.w * visible.h / captureArea >= Self.minimumVisualSurfaceAreaFraction else { return nil }
            return visible
        }.sorted { lhs, rhs in lhs.w * lhs.h > rhs.w * rhs.h }
        return found.reduce(into: []) { kept, surface in
            let held = kept.contains { surface.x >= $0.x && surface.y >= $0.y
                && surface.x + surface.w <= $0.x + $0.w && surface.y + surface.h <= $0.y + $0.h }
            if !held { kept.append(surface) }
        }
    }
    public static func clipped(_ frame: MacAXFrame, to geometry: MacScreenViewGeometry) -> MacAXFrame? {
        let bounds = geometry.bounds
        let x = max(frame.x, bounds.x), y = max(frame.y, bounds.y)
        let w = min(frame.x + frame.w, bounds.x + bounds.w) - x, h = min(frame.y + frame.h, bounds.y + bounds.h) - y
        guard frame.w > 0, frame.h > 0, w > 0, h > 0 else { return nil }
        return MacAXFrame(x: x, y: y, w: w, h: h)
    }
    public static func describedWords(in surfaces: [MacAXFrame], nodes: [MacAXNode], geometry: MacScreenViewGeometry) -> [MacAXFrame] {
        let pictureArea = geometry.bounds.w * geometry.bounds.h * minimumVisualSurfaceAreaFraction
        return nodes.compactMap { node in
            let attributes = node.attributes
            guard let frame = attributes.frame, frame.w > 0, frame.h > 0,
                  MacPerceptionCompiler.readoutRoles.contains(attributes.role)
                      || MacPerceptionCompiler.controlRoles.contains(attributes.role) && frame.w * frame.h < pictureArea,
                  [attributes.title, attributes.value].contains(where: { !($0 ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
                  surfaces.contains(where: { surface in
                      let midX = frame.x + frame.w / 2, midY = frame.y + frame.h / 2
                      return midX > surface.x && midX < surface.x + surface.w && midY > surface.y && midY < surface.y + surface.h
                          && frame.w * frame.h < surface.w * surface.h / 2
                  }) else { return nil }
            return frame
        }
    }
    public static func thinAccessibilityReason(
        accessibilityTrusted: Bool,
        marks: [JSONValue],
        texts: [JSONValue],
        windowArea: Double,
        canvasFraction: Double?,
        sourceTextCount: Int,
        sourceTextCharacters: Int
    ) -> String? {
        guard accessibilityTrusted else { return "no accessibility read" }
        if (canvasFraction ?? 0) >= 0.5 { return "canvas" }
        if sourceTextCharacters >= 80 || sourceTextCount >= 4 { return nil }
        let visibleCharacters = texts.reduce(0) { total, value in
            guard case .object(let item) = value, case .string(let text)? = item["text"] else { return total }
            return total + text.count
        }
        if visibleCharacters >= 80 { return nil }
        let unnamedRoles: Set<String> = ["AXGroup", "AXScrollArea", "AXSplitGroup",
                                         "AXLayoutArea", "AXUnknown", "AXWebArea"]
        let roles = marks.compactMap { value -> (role: String, named: Bool)? in
            guard case .object(let mark) = value, case .string(let role)? = mark["role"] else { return nil }
            let labeled: Bool = {
                switch mark["label"] {
                case .string(let text)?: return !text.trimmingCharacters(in: .whitespaces).isEmpty
                case .object?: return true
                default: return false
                }
            }()
            return (role, labeled && !unnamedRoles.contains(role))
        }
        let named = roles.filter(\.named).count
        let characters = texts.reduce(0) { total, value in
            guard case .object(let item) = value else { return total }
            if case .string(let text)? = item["text"] { return total + text.count }
            return total + 20
        }
        let floor = max(4, Int(windowArea / 100_000))
        guard named + texts.count < floor, characters < 80 else { return nil }
        if named == 0, texts.isEmpty { return roles.isEmpty ? "no controls or words" : "only unnamed groups" }
        return "few controls or words for its size"
    }
    public static let clickableRoles: Set<String> = [
        "AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton",
        "AXMenuItem", "AXMenuBarItem", "AXLink", "AXTextField", "AXTextArea",
        "AXSecureTextField", "AXSearchField", "AXComboBox", "AXSlider",
        "AXIncrementor", "AXStepper", "AXDisclosureTriangle", "AXTabButton",
        "AXToolbarButton", "AXColorWell", "AXSegmentedControl",
        "AXRow", "AXOutlineRow", "AXListItem",
    ]
    public static let scrollableRoles: Set<String> = [
        "AXScrollArea", "AXScrollBar", "AXTable", "AXOutline", "AXList",
        "AXWebArea", "AXCollection",
    ]
    public static func isSecretField(role: String, subrole: String?, label: String?, value: String? = nil) -> Bool {
        if role == "AXSecureTextField" || subrole == "AXSecureTextField" { return true }
        if let shown = value?.trimmingCharacters(in: .whitespaces), !shown.isEmpty,
           shown.allSatisfy({ ["\u{2022}", "\u{25CF}", "\u{00B7}", "\u{2024}", "*"].contains($0) }) { return true }
        guard ["AXTextField", "AXTextArea", "AXComboBox"].contains(role),
              let label = label?.lowercased(), !label.isEmpty else { return false }
        return MacScreenViewTextRedaction.secretFieldLabelTokens.contains { label.contains($0) }
    }
    public static func isMarkable(_ attributes: MacAXAttributes) -> Bool {
        if !attributes.actions.isEmpty { return true }
        if clickableRoles.contains(attributes.role) { return true }
        if scrollableRoles.contains(attributes.role) { return true }
        return false
    }
    public struct Selection: Sendable, Equatable {
        public let marks: [MacScreenViewMark]
        public let omitted: Int
        public let offscreen: Int
        public var truncated: Bool { omitted > 0 }
    }
    private static func precedes(_ lhs: MacAXFrame, _ rhs: MacAXFrame, paths: ([Int], [Int])) -> Bool {
        let left = (lhs.y / 8).rounded(.down), right = (rhs.y / 8).rounded(.down)
        if left != right { return left < right }
        if lhs.x != rhs.x { return lhs.x < rhs.x }
        return MacPerceptionCompiler.pathIsBefore(paths.0, paths.1)
    }
    public static func select(
        nodes: [MacAXNode],
        geometry: MacScreenViewGeometry,
        context: MacScreenViewTextRedaction.NodeSecretContext,
        maxMarks: Int = hardMaxMarks,
        settableAttributes: (MacAXNode) -> [String] = { _ in [] }
    ) -> Selection {
        let cap = max(1, min(maxMarks, hardMaxMarks))
        var candidates: [(frame: MacAXFrame, node: MacAXNode)] = []
        var offscreen = 0
        for node in nodes {
            guard isMarkable(node.attributes) else { continue }
            guard let frame = node.attributes.frame, frame.w > 0, frame.h > 0 else {
                offscreen += 1
                continue
            }
            guard geometry.intersects(frame) else {
                offscreen += 1
                continue
            }
            candidates.append((frame, node))
        }
        candidates.sort { precedes($0.frame, $1.frame, paths: ($0.node.path, $1.node.path)) }
        let kept = candidates.prefix(cap)
        var marks: [MacScreenViewMark] = []
        marks.reserveCapacity(kept.count)
        let names = LabelIndex(nodes)
        for (index, candidate) in kept.enumerated() {
            let attributes = candidate.node.attributes
            let named = labelEvidence(for: candidate.node, in: names)
            let label = named.label, ownLabel = named.source == "value" ? nil : label
            let caption = context.caption(at: candidate.node.path)
            func withheld(_ result: JSONValue?) -> JSONValue? {
                if case .object = result { return result }
                return nil
            }
            let valueDisclosure = MacScreenViewTextRedaction.redactedNodeValue(
                attributes, valueChars: .max, caption: caption, inferredCaption: ownLabel)
            let labelValueRedaction = named.node.flatMap { node -> JSONValue? in
                if node.path == candidate.node.path { return withheld(valueDisclosure) }
                guard node.attributes.title == nil else { return nil }
                return withheld(MacScreenViewTextRedaction.redactedNodeValue(node.attributes, caption: context.caption(at: node.path)))
            }
            let labelRedaction = labelValueRedaction ?? label.flatMap { text in
                withheld(MacScreenViewTextRedaction.redactedLegendString(text, valueChars: MacAXLimits.hardValueChars,
                    caption: context.caption(for: text, of: named.node ?? candidate.node)))
            }
            marks.append(MacScreenViewMark(
                mark: index + 1,
                role: attributes.role,
                subrole: attributes.subrole,
                label: label,
                labelSource: named.source,
                value: attributes.value,
                secret: isSecretField(
                    role: attributes.role,
                    subrole: attributes.subrole,
                    label: ownLabel
                ),
                enabled: attributes.enabled,
                frame: candidate.frame,
                path: candidate.node.path,
                actions: attributes.actions,
                actionsUnreadable: attributes.actionsUnreadable,
                attributeGaps: attributes.attributeGaps,
                settableAttributes: settableAttributes(candidate.node),
                caption: caption,
                labelRedaction: labelRedaction,
                valueDisclosure: valueDisclosure
            ))
        }
        return Selection(
            marks: marks,
            omitted: max(0, candidates.count - kept.count),
            offscreen: offscreen
        )
    }
    public struct LabelIndex: Sendable {
        let nodes: [MacAXNode]
        let children: [[Int]: [Int]]
        public init(_ nodes: [MacAXNode]) {
            var children: [[Int]: [Int]] = [:]
            for (index, node) in nodes.enumerated() {
                if !node.path.isEmpty { children[Array(node.path.dropLast()), default: []].append(index) }
            }
            self.nodes = nodes
            self.children = children
        }
    }
    public static func inferLabel(
        for node: MacAXNode,
        in index: LabelIndex
    ) -> (label: String?, source: String) {
        let evidence = labelEvidence(for: node, in: index)
        return (evidence.label, evidence.source)
    }
    private static func labelEvidence(
        for node: MacAXNode, in index: LabelIndex
    ) -> (label: String?, source: String, node: MacAXNode?) {
        let nodes = index.nodes
        if node.attributes.labelUnreadable { return (nil, "unreadable", nil) }
        if let title = node.attributes.title, !title.isEmpty { return (title, "title", nil) }
        if !isSecretField(role: node.attributes.role, subrole: node.attributes.subrole, label: nil),
           !scrollPositionRoles.contains(node.attributes.role),
           let value = node.attributes.value?.trimmingCharacters(in: .whitespacesAndNewlines),
           !value.isEmpty, value.count <= 60 {
            return (value, "value", node)
        }
        if MacLookHandle.contentIdentityRoles.contains(node.attributes.role) {
            var budget = 3
            func descendantText(path: [Int], depth: Int) -> (text: String, node: MacAXNode)? {
                guard depth < 2 else { return nil }
                for child in (index.children[path] ?? []).map({ nodes[$0] }) {
                    guard budget > 0 else { return nil }
                    budget -= 1
                    if let text = child.attributes.title ?? child.attributes.value {
                        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty { return (trimmed, child) }
                    }
                    if let deeper = descendantText(path: child.path, depth: depth + 1) { return deeper }
                }
                return nil
            }
            if let evidence = descendantText(path: node.path, depth: 0) {
                return (evidence.text, "descendant_text", evidence.node)
            }
        }
        return (nil, "none", nil)
    }
    static let scrollPositionRoles: Set<String> = ["AXScrollBar", "AXValueIndicator"]
    public static let textRoles: Set<String> = [
        "AXStaticText", "AXHeading", "AXLabel", "AXValueIndicator",
    ]
    public struct VisibleText: Sendable, Equatable {
        public let text: String
        public let frame: MacAXFrame
        public let redactionReason: String?
        public init(text: String, frame: MacAXFrame, redactionReason: String? = nil) {
            self.text = text
            self.frame = frame
            self.redactionReason = redactionReason
        }
        public func toJSON(valueChars: Int = MacAXLimits.hardValueChars) -> JSONValue {
            .object([
                "text": redactionReason.map {
                    MacScreenViewTextRedaction.redactedText(text, reason: $0)
                } ?? .string(MacAccessibilityReader.truncate(text, to: valueChars)),
                "frame": frame.toJSON(),
            ])
        }
    }
    public struct TextSelection: Sendable, Equatable {
        public let items: [VisibleText]
        public let omitted: Int
    }
    public static func visibleText(
        nodes: [MacAXNode],
        geometry: MacScreenViewGeometry,
        context: MacScreenViewTextRedaction.NodeSecretContext,
        limit: Int = hardMaxTextItems
    ) -> TextSelection {
        let cap = max(1, min(limit, hardMaxTextItems))
        var candidates: [(frame: MacAXFrame, text: String, node: MacAXNode)] = []
        var seen: Set<String> = []
        for node in nodes {
            guard textRoles.contains(node.attributes.role) else { continue }
            guard let raw = node.attributes.title ?? node.attributes.value else { continue }
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            guard let frame = node.attributes.frame, frame.w > 0, frame.h > 0,
                  geometry.intersects(frame) else { continue }
            let key = "\(text)|\(frame.x.rounded(.towardZero))|\(frame.y.rounded(.towardZero))"
            guard seen.insert(key).inserted else { continue }
            candidates.append((frame, text, node))
        }
        candidates.sort { precedes($0.frame, $1.frame, paths: ($0.node.path, $1.node.path)) }
        return TextSelection(
            items: candidates.prefix(cap).map {
                MacScreenViewTextRedaction.applied(to: VisibleText(text: $0.text, frame: $0.frame), from: $0.node, context: context)
            },
            omitted: max(0, candidates.count - cap)
        )
    }
    public static func fitImage(
        maxBytes: Int,
        ladder: [Double] = [1.0, 0.75, 0.5, 0.35, 0.25],
        encode: (Double) -> Data?
    ) -> (data: Data, downscale: Double)? {
        let cap = max(1, maxBytes)
        for rung in ladder {
            guard let data = encode(rung) else { continue }
            if data.count <= cap { return (data, rung) }
        }
        return nil
    }
}
