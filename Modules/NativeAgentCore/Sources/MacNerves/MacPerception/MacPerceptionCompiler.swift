import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import ApplicationServices
import AppKit
import os
// Blueprint: | `MacPerceptionCompiler.swift` | `MacPerceptionCompiler`: One AX snapshot supplies graded, redacted perception and stable target handles; its compile runs in stages over one `PerceptCompilation` |
public enum MacPerceptionCompiler {
    public static let glanceMaxChars = 220
    public static let lookByteBudget = 6144
    static func displayText(_ raw: String?, json: JSONValue?) -> String? {
        guard let raw else { return nil }
        guard let json else { return safeDisplay(raw) }
        if case .string(let clear) = json { return clear }
        return nil
    }
    public static let maxAffordances = MacScreenViewBuilder.hardMaxMarks
    public static let maxLandmarks = 12
    public static let maxLandmarkDepth = 6
    public static let affordanceValueChars = 40
    public static let maxReadouts = 12
    static func comparisonCaps(
        for percept: MacLookPercept, renderedAffordances: Int? = nil,
        maxAffordances: Int? = nil, maxNodes: Int? = nil, maxDepth: Int? = nil
    ) -> MacLookCompileCaps {
        let affordancesOmitted = percept.affordancesOmitted > 0 || renderedAffordances.map { $0 < percept.affordances.count } == true
        return MacLookCompileCaps(truncated: percept.truncated, affordancesOmitted: affordancesOmitted,
                                  maxAffordances: maxAffordances, maxNodes: maxNodes, maxDepth: maxDepth)
    }
    public static let affordanceRankingName = "controls_first"
    public static let readoutRoles: Set<String> = [
        "AXStaticText", "AXHeading", "AXValueIndicator", "AXLevelIndicator",
        "AXProgressIndicator", "AXTextField", "AXTextArea",
    ]
    public static let controlRoles: Set<String> = [
        "AXButton", "AXMenuButton", "AXPopUpButton", "AXCheckBox",
        "AXRadioButton", "AXTab", "AXLink", "AXMenuItem", "AXComboBox",
        "AXSlider", "AXDisclosureTriangle", "AXIncrementor",
    ]
    static let contentRoles: Set<String> = MacLookHandle.contentIdentityRoles.union([
        "AXOutline", "AXTable", "AXList", "AXCollection", "AXGrid", "AXBrowser", "AXWebArea", "AXLink",
    ])
    public static let controlContainerRoles: Set<String> = [
        "AXToolbar", "AXSheet", "AXMenuBar", "AXMenu",
    ]
    static func fairShare(_ members: [Int], paths: [[Int]], budget: Int, depth: Int) -> [Int] {
        guard members.count > budget else { return members }
        guard budget > 0 else { return [] }
        var order: [Int] = []
        var branches: [Int: [Int]] = [:]
        for member in members {
            let path = paths[member]
            let key = depth < path.count ? path[depth] : -1 - member
            if branches[key] == nil { order.append(key) }
            branches[key, default: []].append(member)
        }
        if order.count == 1 {
            return fairShare(members, paths: paths, budget: budget, depth: depth + 1)
        }
        var left = budget
        var shares: [Int: Int] = [:]
        let bySize = order.sorted { (branches[$0]?.count ?? 0) < (branches[$1]?.count ?? 0) }
        for (index, key) in bySize.enumerated() {
            let share = min(branches[key]?.count ?? 0, left / (bySize.count - index))
            shares[key] = share
            left -= share
        }
        return order.flatMap { key in
            fairShare(branches[key] ?? [], paths: paths, budget: shares[key] ?? 0, depth: depth + 1)
        }
    }
    public static let interactiveRoles: Set<String> = [
        "AXButton", "AXSwitch", "AXSearchField",
        "AXTextField", "AXTextArea", "AXLink", "AXCheckBox", "AXPopUpButton",
        "AXComboBox", "AXSlider", "AXRadioButton", "AXMenuButton", "AXTab",
        "AXMenuItem",
        "AXSecureTextField",
    ]
    public static func isInteractive(_ attributes: MacAXAttributes) -> Bool {
        if attributes.actions.contains("AXPress") { return true }
        return interactiveRoles.contains(attributes.role)
    }
    public static let landmarkKinds: [String: String] = [
        "AXToolbar": "toolbar",
        "AXOutline": "sidebar",
        "AXTable": "table",
        "AXList": "list",
        "AXScrollArea": "scrollarea",
        "AXWebArea": "webarea",
        "AXSheet": "sheet",
        "AXTabGroup": "tabgroup",
    ]
    static let raisedRoles: Set<String> = ["AXPopover", "AXMenu", "AXDrawer"]
    public static let modalSubroles: Set<String> = [
        "AXDialog", "AXSystemDialog", "AXSheet",
    ]
    static func safeDisplay(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard MacScreenViewTextRedaction.standaloneSecretReason(trimmed) == nil else { return nil }
        return MacAccessibilityReader.truncate(trimmed, to: 40)
    }
    static let captionedRoles: Set<String> = ["AXTextField", "AXComboBox", "AXPopUpButton"]
    static func captionText(_ raw: String?) -> String? {
        var text = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasSuffix(":") { text.removeLast() }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
    struct Reading {
        let snapshot: MacAXTreeSnapshot
        let ordered: [MacAXNode]
        let secretContext: MacScreenViewTextRedaction.NodeSecretContext

        init(_ snapshot: MacAXTreeSnapshot) {
            self.snapshot = snapshot
            secretContext = MacScreenViewTextRedaction.nodeSecretContext(snapshot.nodes)
            ordered = snapshot.nodes.sorted { pathIsBefore($0.path, $1.path) }
        }
    }
    static func compile(
        _ reading: Reading,
        app: MacAXAppInfo?,
        windowTitle: String?,
        focusPath: [Int]? = nil,
        maxAffordances: Int = MacPerceptionCompiler.maxAffordances,
        uncapped: Bool = false
    ) -> MacLookPercept {
        let cap = uncapped ? Int.max : max(1, min(maxAffordances, MacPerceptionCompiler.maxAffordances))
        let perception = PerceptCompilation(reading, app: app, windowTitle: windowTitle,
            focusPath: focusPath, uncapped: uncapped, cap: cap)
        perception.mintHandles()
        perception.collect()
        perception.rankAndCap()
        perception.readFocus()
        return perception.readoutsAndPercept()
    }
    private final class PerceptCompilation {
        let reading: Reading
        let app: MacAXAppInfo?
        let windowTitle: String?
        let focusPath: [Int]?
        let uncapped: Bool
        let cap: Int
        var byPath: [[Int]: MacAXNode] = [:]
        var childrenByParent: [[Int]: [MacAXNode]] = [:]
        var ancestorLabelByPath: [[Int]: String] = [:]
        var contentNameByPath: [[Int]: String] = [:]
        var handleByPath: [[Int]: String] = [:]
        var ambiguityByPath: [[Int]: String] = [:]
        var affordances: [MacLookAffordance] = []
        var landmarks: [MacLookLandmark] = []
        var unlabeled: [String: Int] = [:]
        var interactiveCount = 0
        var labeledCount = 0
        var omitted = 0
        var modal: MacLookModal?
        var readoutCandidates: [(node: MacAXNode, text: String, source: String)] = []
        var focus: MacLookFocus?

        init(_ reading: Reading, app: MacAXAppInfo?, windowTitle: String?, focusPath: [Int]?, uncapped: Bool, cap: Int) {
            self.reading = reading
            self.app = app
            self.windowTitle = windowTitle
            self.focusPath = focusPath
            self.uncapped = uncapped
            self.cap = cap
        }
        func redacted(_ text: String, of node: MacAXNode, under caption: String?, isValue: Bool = false) -> JSONValue {
            if isValue, MacScreenViewTextRedaction.withholdsValue(node.attributes) {
                return MacInjectionResultRedaction.redactedSecret(text)
            }
            return MacScreenViewTextRedaction.redactedLegendString(
                text,
                valueChars: uncapped ? max(1, text.count) : affordanceValueChars,
                under: caption,
                caption: reading.secretContext.caption(for: text, of: node)
            )
        }
        func isContent(_ node: MacAXNode) -> Bool {
            contentRoles.contains(node.attributes.role) || (0..<node.path.count).contains { depth in
                guard let role = byPath[Array(node.path.prefix(depth))]?.attributes.role else { return false }
                return contentRoles.contains(role) || role == "AXMenuItem" && node.attributes.role == "AXMenuItem"
            }
        }
        func contentName(of node: MacAXNode) -> String? {
            let attributes = node.attributes
            guard MacLookHandle.contentIdentityRoles.contains(attributes.role) else { return nil }
            guard attributes.title.trimmedNonEmpty == nil else { return nil }
            guard !(isInteractive(attributes) && attributes.value.trimmedNonEmpty != nil) else { return nil }
            var texts: [String] = []
            func scan(_ path: [Int], depth: Int) {
                guard depth < 2 else { return }
                for child in childrenByParent[path] ?? [] where !controlRoles.contains(child.attributes.role) {
                    if let text = child.attributes.title.trimmedNonEmpty ?? child.attributes.value.trimmedNonEmpty {
                        texts.append(text)
                    } else { scan(child.path, depth: depth + 1) }
                }
            }
            scan(node.path, depth: 0)
            guard !texts.isEmpty else { return nil }
            return MacLookHandle.token(fingerprint: texts.joined(separator: "\n").lowercased())
        }
        func ancestors(of path: [Int]) -> [(role: String, title: String?)] {
            var chain: [(role: String, title: String?)] = []
            guard !path.isEmpty else { return chain }
            for depth in 0..<path.count {
                let prefix = Array(path.prefix(depth))
                guard let node = byPath[prefix] else { continue }
                let label = prefix.isEmpty ? nil : ancestorLabelByPath[prefix]
                chain.append((node.attributes.role, label))
            }
            return chain
        }
        func mintHandles() {
            let ordered = reading.ordered
            for node in reading.snapshot.nodes { byPath[node.path] = node }
            for node in ordered where !node.path.isEmpty {
                childrenByParent[Array(node.path.dropLast()), default: []].append(node)
            }
            for node in ordered {
                let title = node.attributes.title.trimmedNonEmpty
                let content = title == nil ? contentName(of: node) : nil
                let label: String? = title ?? content
                if let label { ancestorLabelByPath[node.path] = label }
                if let content { contentNameByPath[node.path] = content }
            }
            let fingerprints = ordered.map { node in
                MacLookHandle.fingerprint(
                    role: node.attributes.role,
                    subrole: node.attributes.subrole,
                    title: node.attributes.title.trimmedNonEmpty,
                    ancestors: ancestors(of: node.path),
                    contentName: contentNameByPath[node.path]
                )
            }
            var tokens = fingerprints.map { MacLookHandle.token(fingerprint: $0) }
            var unbound: [Int: Int] = [:]
            let alike = Dictionary(grouping: ordered.indices.filter { isInteractive(ordered[$0].attributes) }) { tokens[$0] }.values.filter { $0.count > 1 }
            let named = alike.isEmpty ? [] : ordered.compactMap { node -> (path: [Int], text: String)? in
                let attributes = node.attributes
                let text = attributes.title.trimmedNonEmpty
                    ?? (["AXStaticText", "AXHeading"].contains(attributes.role) ? attributes.value.trimmedNonEmpty : nil)
                return text.map { (node.path, $0) }
            }
            for members in alike {
                let own = MacOwnWords.nearest(to: members.map { (ordered[$0].path, ordered[$0].attributes.title) }, inPathOrder: named)
                for (member, words) in zip(members, own) {
                    if let words { tokens[member] = MacLookHandle.token(fingerprint: fingerprints[member] + "@" + words.lowercased()) }
                    else { unbound[member] = members.count }
                }
            }
            for (index, minted) in MacLookHandle.mint(tokens: tokens).enumerated() {
                let path = ordered[index].path
                handleByPath[path] = minted.handle
                ambiguityByPath[path] = minted.ambiguity ?? unbound[index].map { MacLookHandle.ambiguityNote(ordinal: 1, total: $0) }
            }
        }
        func collect() {
            let ordered = reading.ordered
            for node in ordered {
                let attributes = node.attributes
                let depth = node.path.count + 1
                let isDialog = attributes.subrole == "AXDialog" || attributes.subrole == "AXSystemDialog"
                if depth <= maxLandmarkDepth, landmarks.count < maxLandmarks,
                   let kind = landmarkKinds[attributes.role] ?? (isDialog ? "dialog" : nil) {
                    let label = attributes.title.trimmedNonEmpty
                    landmarks.append(MacLookLandmark(
                        kind: kind,
                        role: attributes.role,
                        label: label,
                        depth: depth,
                        path: node.path,
                        frame: attributes.frame,
                        labelJSON: label.map { redacted($0, of: node, under: nil) },
                        enabled: attributes.enabled
                    ))
                }
                if modal == nil, !node.path.isEmpty {
                    let isSheet = attributes.role == "AXSheet" || attributes.subrole == "AXSheet"
                    if isSheet || isDialog {
                        let titled = attributes.title.trimmedNonEmpty
                        let messageNode = titled == nil ? firstStaticText(under: node.path, in: ordered) : nil
                        let label = titled ?? messageNode.flatMap { $0.attributes.title.trimmedNonEmpty ?? $0.attributes.value.trimmedNonEmpty }
                        modal = MacLookModal(
                            role: attributes.role,
                            subrole: attributes.subrole,
                            label: label,
                            path: node.path,
                            labelJSON: label.map {
                                redacted($0, of: messageNode ?? node, under: nil,
                                         isValue: messageNode != nil && messageNode?.attributes.title.trimmedNonEmpty == nil)
                            }
                        )
                    }
                }
                guard isInteractive(attributes) else {
                    let value = attributes.value.trimmedNonEmpty
                    let isReadoutRole = readoutRoles.contains(attributes.role)
                    let containerValue = (landmarkKinds[attributes.role] != nil || attributes.role == "AXGroup")
                        ? value
                        : nil
                    if isReadoutRole || containerValue != nil {
                        let text = value ?? (isReadoutRole ? attributes.title.trimmedNonEmpty : nil)
                        if let text {
                            readoutCandidates.append((node, text, value != nil ? "value" : "title"))
                        }
                    }
                    continue
                }
                interactiveCount += 1
                let title = attributes.title == attributes.role ? nil : attributes.title.trimmedNonEmpty
                let value = attributes.value.trimmedNonEmpty
                let label: String
                let labelSource: String
                if attributes.labelUnreadable {
                    label = ""
                    labelSource = "unreadable"
                } else if let title {
                    label = title
                    labelSource = "title"
                } else if let value {
                    label = value
                    labelSource = "value"
                } else {
                    label = ""
                    labelSource = "unlabeled"
                    unlabeled[attributes.role, default: 0] += 1
                }
                if labelSource != "unlabeled", labelSource != "unreadable" { labeledCount += 1 }
                let shownValue = labelSource == "value" ? nil : value
                affordances.append(MacLookAffordance(
                    handle: handleByPath[node.path] ?? "",
                    role: attributes.role,
                    subrole: attributes.subrole,
                    label: label,
                    labelSource: labelSource,
                    value: shownValue,
                    secret: MacScreenViewBuilder.isSecretField(
                        role: attributes.role,
                        subrole: attributes.subrole,
                        label: title
                    ),
                    enabled: attributes.enabled,
                    selected: attributes.selected,
                    frame: attributes.frame,
                    path: node.path,
                    labelJSON: redacted(label, of: node, under: nil, isValue: labelSource == "value"),
                    valueJSON: shownValue.map { redacted($0, of: node, under: title, isValue: true) },
                    handleAmbiguity: ambiguityByPath[node.path],
                    placeholder: attributes.placeholder.trimmedNonEmpty,
                    placeholderJSON: attributes.placeholder.trimmedNonEmpty.map { redacted($0, of: node, under: nil) },
                    state: attributes.state,
                    inContent: isContent(node)
                ))
            }
        }
        func rankAndCap() {
            func rankTier(_ affordance: MacLookAffordance) -> Int {
                if controlRoles.contains(affordance.role) { return 0 }
                for depth in 0..<affordance.path.count {
                    let ancestor = byPath[Array(affordance.path.prefix(depth))]
                    if let role = ancestor?.attributes.role, controlContainerRoles.contains(role) {
                        return 0
                    }
                    if let subrole = ancestor?.attributes.subrole, modalSubroles.contains(subrole) {
                        return 0
                    }
                }
                return 1
            }
            let ranked = Dictionary(grouping: affordances, by: rankTier)
            let controlCount = ranked[0]?.count ?? 0
            affordances = (ranked[0] ?? []) + (ranked[1] ?? [])
            if affordances.count > cap {
                omitted = affordances.count - cap
                func protected(_ affordance: MacLookAffordance) -> Bool {
                    if affordance.path == focusPath || affordance.selected == true { return true }
                    return (0..<affordance.path.count).contains { depth in
                        guard let ancestor = byPath[Array(affordance.path.prefix(depth))]?.attributes else { return false }
                        return ancestor.role == "AXSheet"
                            || ["AXDialog", "AXSystemDialog", "AXSheet"].contains(ancestor.subrole ?? "")
                    }
                }
                var kept = Set(affordances.indices.filter { protected(affordances[$0]) }.prefix(cap))
                var remaining = cap - kept.count
                for tier in [0..<controlCount, controlCount..<affordances.count] where remaining > 0 {
                    let members = tier.filter { !kept.contains($0) }
                    let chosen = members.count <= remaining
                        ? members
                        : MacPerceptionCompiler.fairShare(members, paths: affordances.map(\.path), budget: remaining, depth: 0)
                    kept.formUnion(chosen)
                    remaining -= chosen.count
                }
                affordances = affordances.indices.filter { kept.contains($0) }.map { affordances[$0] }
            }
        }
        func readFocus() {
            if let focusPath, let node = byPath[focusPath] {
                let title = node.attributes.title.trimmedNonEmpty
                let label = title ?? node.attributes.value.trimmedNonEmpty
                focus = MacLookFocus(
                    role: node.attributes.role,
                    label: label,
                    handle: handleByPath[focusPath],
                    path: focusPath,
                    labelJSON: label.map { redacted($0, of: node, under: nil, isValue: title == nil) },
                    selectionRange: node.attributes.selectionRange,
                    enabled: node.attributes.enabled
                )
            }
        }
        func readoutsAndPercept() -> MacLookPercept {
            let snapshot = reading.snapshot
            let rootNode = byPath[[]]
            let title = windowTitle.trimmedNonEmpty
            func readoutTier(_ path: [Int]) -> Int {
                if let modalPath = modal?.path,
                   path.count > modalPath.count,
                   Array(path.prefix(modalPath.count)) == modalPath { return 0 }
                if let focusPath {
                    if path.count > focusPath.count, Array(path.prefix(focusPath.count)) == focusPath { return 1 }
                    if path.count == focusPath.count, path.dropLast() == focusPath.dropLast() { return 1 }
                }
                for depth in 0..<path.count {
                    let ancestor = byPath[Array(path.prefix(depth))]
                    if let role = ancestor?.attributes.role,
                       let kind = landmarkKinds[role],
                       kind == "scrollarea" || kind == "webarea" || kind == "table" { return 2 }
                }
                return 3
            }
            var readoutBuckets = Array(repeating: [MacLookReadout](), count: 4)
            for candidate in readoutCandidates {
                let tier = readoutTier(candidate.node.path)
                readoutBuckets[tier].append(MacLookReadout(
                    handle: handleByPath[candidate.node.path],
                    role: candidate.node.attributes.role,
                    text: candidate.text,
                    source: candidate.source,
                    path: candidate.node.path,
                    nearFocus: tier == 1,
                    inModal: tier == 0,
                    textJSON: redacted(
                        candidate.text,
                        of: candidate.node,
                        under: candidate.source == "value" ? candidate.node.attributes.title : nil,
                        isValue: candidate.source == "value"
                    ),
                    handleAmbiguity: ambiguityByPath[candidate.node.path]
                ))
            }
            let readouts = readoutBuckets.flatMap { $0 }
            return MacLookPercept(
                app: app,
                windowTitle: title,
                focus: focus,
                modal: modal,
                landmarks: landmarks,
                affordances: affordances,
                unlabeledByRole: unlabeled,
                affordancesOmitted: omitted,
                interactiveCount: interactiveCount,
                labeledCount: labeledCount,
                truncated: snapshot.truncated,
                truncationReasons: snapshot.truncationReasons,
                skippedAtLeast: snapshot.skippedAtLeast,
                readFailures: snapshot.readFailures,
                windowTitleJSON: title.map { text in
                    rootNode.map { redacted(text, of: $0, under: nil) }
                        ?? MacScreenViewTextRedaction.redactedLegendString(text, valueChars: affordanceValueChars)
                },
                readouts: readouts,
                raised: snapshot.nodes.count(where: { raisedRoles.contains($0.attributes.role) }),
                readoutLimit: uncapped ? nil : maxReadouts
            )
        }
    }
    private static func firstStaticText(under path: [Int], in ordered: [MacAXNode]) -> MacAXNode? {
        for node in ordered where node.path.count > path.count && Array(node.path.prefix(path.count)) == path {
            guard node.attributes.role == "AXStaticText" else { continue }
            if node.attributes.title.trimmedNonEmpty ?? node.attributes.value.trimmedNonEmpty != nil {
                return node
            }
        }
        return nil
    }
    static func pathIsBefore(_ lhs: [Int], _ rhs: [Int]) -> Bool {
        lhs.lexicographicallyPrecedes(rhs)
    }
}
