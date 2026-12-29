import Foundation
import NativeAgentShared
import SenseCore
import NativeAgentCore
import PersistenceCore
import DeskCore
import AppKit
import CoreGraphics
import ApplicationServices
import UserNotifications
import os
import CoreText
import ScreenCaptureKit
// Blueprint: | `MacControl+AXObservation.swift` | Anchored AX search retains optional-attribute and action-name gaps |
extension MacControl {
    func axSnapshot(
        limits: MacAXLimits,
        pid: Int32? = nil,
        context: MacOperationContext
    ) -> MacAnchoredRead {
        anchoredSnapshot(limits: limits, pid: pid, window: nil, context: context)
    }
    static let selfInspectionError = "self_inspection_unsupported"
    static let selfInspectionNote =
        "NativeAgent's own controls are the user's, and are not read through Accessibility. "
        + "mac.look app:\"NativeAgent\" shows its windows as they stand; page.screenshot draws a page apart; "
        + "app {page:\"current\"} for pages, settings and actions; "
        + "setting.set for controls; chat.* for drafts, sending, model, Think and cards; page.show to select a page. "
        + "desk.read, mind.inner_state and agent.introspect read NativeAgent's state."
    func runningAppProjection(context: MacOperationContext) -> [String: JSONValue] {
        let front = accessibilitySource(context: context).frontmostApp()?.processIdentifier
        let apps = accessibilitySource(context: context).runningApps().filter(\.isDockApp).sorted {
            if ($0.processIdentifier == front) != ($1.processIdentifier == front) { return $0.processIdentifier == front }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
        return ["running_apps": .array(apps.prefix(24).map {
            .object(["name": .string(String($0.name.prefix(80))), "front": .bool($0.processIdentifier == front)])
        }), "running_apps_omitted": .int(Int64(max(0, apps.count - 24)))]
    }
    func selfInspectionResult(action: String, started: Date, context: MacOperationContext) -> MacControlResult {
        MacControlResult(
            ok: false,
            action: action,
            output: .object([
                "trusted": .bool(true),
                "status": .string(Self.selfInspectionError),
                "error": .string(Self.selfInspectionError),
                "message": .string(Self.selfInspectionNote),
                "frontmost_app": accessibilitySource(context: context).frontmostApp()?.toJSON() ?? .null,
            ].merging(runningAppProjection(context: context)) { _, new in new }),
            error: Self.selfInspectionError,
            durationMs: Int(now().timeIntervalSince(started) * 1000)
        )
    }
    enum MacAnchoredRead {
        case read(MacAXRead)
        case appGone
        case windowGone
        case windowDrifted(String)
        case rendererUnavailable(String)
        case selfProcess
    }
    func anchoredSnapshot(
        limits: MacAXLimits,
        pid: Int32?,
        window: MacAXWindowIdentity?,
        complete: Bool = false,
        section: String? = nil,
        context: MacOperationContext
    ) -> MacAnchoredRead {
        do { return try MacAXAttributeRead.checked(context: context) { context in
            anchoredSnapshotRead(limits: limits, pid: pid, window: window, complete: complete, section: section, context: context)
        } } catch { return .rendererUnavailable(error.localizedDescription) }
    }
    private func anchoredSnapshotRead(limits: MacAXLimits, pid: Int32?, window: MacAXWindowIdentity?,
        complete: Bool, section: String?, context: MacOperationContext) -> MacAnchoredRead {
        if PersonOnlyWindows.isOwnProcess(pid) { return .selfProcess }
        if accessibilitySource(context: context) is SystemMacAXElementSource,
           let target = pid ?? accessibilitySource(context: context).frontmostApp()?.processIdentifier, !PersonOnlyWindows.isOwnProcess(target) {
            do { try SystemMacAXElementSource.ensureRenderer(AXUIElementCreateApplication(target), refresh: true, context: context) }
            catch { return .rendererUnavailable(error.localizedDescription) }
        }
        let root: MacAXElementRef
        var identity: MacAXWindowIdentity?
        func pick(_ root: MacAXElementRef) -> MacAXElementRef {
            context.capture?.root = (accessibilitySource(context: context) as? SystemMacAXElementSource)?.element(root)
                .map(MacAXNativeElementIdentity.init(element:))
            return root
        }
        if let pid, let window {
            let candidates = accessibilitySource(context: context).windowRoots(pid: pid, context: context)
            guard !candidates.isEmpty else { return .appGone }
            switch MacAXWindowIdentity.match(
                window,
                among: candidates.map { (handle: $0, identity: $0.identity) }
            ) {
            case .matched(let hit, _):
                root = pick(hit.ref)
                identity = hit.identity
            case .gone:
                return .windowGone
            case .ambiguous(let reason):
                return .windowDrifted(reason)
            }
        } else if let pid {
            guard let preferred = accessibilitySource(context: context).windowRoot(pid: pid, context: context).map(pick),
                  let attributes = accessibilitySource(context: context).attributes(of: preferred, context: context) else { return .appGone }
            root = preferred
            identity = MacAXWindowIdentity(
                pid: pid, index: nil, role: attributes.role,
                subrole: attributes.subrole, title: attributes.title, frame: attributes.frame,
                attributeGaps: attributes.attributeGaps
            )
        } else {
            if let front = accessibilitySource(context: context).frontmostApp(),
               PersonOnlyWindows.isOwnProcess(front.processIdentifier) {
                return .selfProcess
            }
            guard let front = accessibilitySource(context: context).frontmostApp(),
                  let frontmost = accessibilitySource(context: context).windowRoot(pid: front.processIdentifier, context: context).map(pick) else { return .appGone }
            root = frontmost
            if let attributes = accessibilitySource(context: context).attributes(of: root, context: context) {
                identity = MacAXWindowIdentity(
                    pid: front.processIdentifier,
                    index: nil,
                    role: attributes.role,
                    subrole: attributes.subrole,
                    title: attributes.title,
                    frame: attributes.frame,
                    attributeGaps: attributes.attributeGaps
                )
            }
        }
        identity = identity?.retainingWindow(root, in: accessibilitySource(context: context), context: context)
        if context.capture?.file?.matches(identity) == false { return .windowDrifted("document_or_window_changed") }
        var sectionRoot = root
        var sectionPath: [Int] = []
        var ancestors: [MacAXNode] = []
        var capturedSection: String?
        if let section {
            let needle = MacFourVerbs.normalize(section)
            let match = MacAccessibilityReader.findFirst(source: accessibilitySource(context: context), root: root,
                maxDepth: MacAXLimits.deepPageMaxDepth, nodeBudget: MacAXLimits.deepPageMaxNodes, context: context) { _, _, attributes in
                guard MacPerceptionCompiler.landmarkKinds[attributes.role] != nil || attributes.role == "AXGroup"
                    || attributes.subrole?.hasPrefix("AXLandmark") == true else { return false }
                let raw = attributes.displayTitle ?? attributes.title ?? attributes.value
                let redacted = raw.flatMap { value -> String? in
                    if case .string(let text) = MacScreenViewTextRedaction.redactedLegendString(value, valueChars: value.count) { return text }
                    return nil
                }
                let name = MacScreenPageCompiler.ownName(attributes, text: redacted)
                return [name, MacScreenPageCompiler.sectionName(attributes, name: name),
                        MacScreenRender.kindName(role: attributes.role)].compactMap { $0 }.contains { MacFourVerbs.normalize($0) == needle }
            }
            if let hit = match.hit {
                capturedSection = section
                sectionRoot = hit.ref
                sectionPath = hit.path
                var ancestor = root
                for (depth, index) in sectionPath.enumerated() {
                    guard let attributes = accessibilitySource(context: context).attributes(of: ancestor, context: context) else { return .windowDrifted(
                        "section_changed") }
                    ancestors.append(MacAXNode(attributes: attributes, path: Array(sectionPath.prefix(depth)), element: ancestor))
                    let children = accessibilitySource(context: context).children(of: ancestor, limit: index + 1, context: context)
                    guard children.indices.contains(index) else { return .windowDrifted("section_changed") }
                    ancestor = children[index]
                }
                guard accessibilitySource(context: context).sameElement(ancestor, sectionRoot) else { return .windowDrifted("section_changed") }
            }
        }
        let walk = MacAccessibilityReader.walk(
            source: accessibilitySource(context: context),
            root: sectionRoot,
            limits: limits,
            complete: complete
        , context: context)
        let snapshot = walk.rebased(at: sectionPath, ancestors: ancestors)
        guard let ownerPID = identity?.pid ?? pid,
              let app = accessibilitySource(context: context).appInfo(pid: ownerPID) else { return .appGone }
        let focusPath = accessibilitySource(context: context).focusedElementPath(in: snapshot, relativeTo: root, context: context)
        return .read(MacAXRead(
            snapshot: snapshot,
            app: app,
            rootTitle: snapshot.nodes.first?.attributes.title,
            focusPath: focusPath,
            root: root,
            windowIdentity: identity,
            section: capturedSection
        ))
    }
    func pageScoped(
        _ windowRead: MacAXRead,
        limits: MacAXLimits,
        scope: MacLookScope,
        completeWindow: Bool = false,
        context: MacOperationContext
    ) throws -> (read: MacAXRead, seam: [String: JSONValue]) {
        var seam: [String: JSONValue] = [:]
        if let section = windowRead.section {
            return (windowRead, ["scope": .string("section"), "scope_name": .string(section), "complete_window": .bool(false)])
        }
        if completeWindow {
            seam["scope"] = .string("both")
            seam["complete_window"] = .bool(true)
            seam["web_area_count"] = .int(Int64(windowRead.snapshot.nodes.count { $0.attributes.role == "AXWebArea" }))
            return (windowRead, seam)
        }
        guard scope != .chrome else { return (windowRead, ["scope": .string("chrome")]) }
        let chromium = try MacChromiumAccessibility.looksChromium(bundleId: windowRead.app?.bundleIdentifier, pid: windowRead.app?.processIdentifier)
        if chromium, !MacChromiumAccessibility.isChromiumBrowser(bundleId: windowRead.app?.bundleIdentifier) {
            let snapshot = windowRead.snapshot
            let webAreas = snapshot.nodes.filter { $0.attributes.role == "AXWebArea" }
            let hasContent = snapshot.nodes.contains { node in
                webAreas.contains { node.path.count > $0.path.count && node.path.starts(with: $0.path) }
                    && [node.attributes.title, node.attributes.value].contains {
                        !($0?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                    }
            }
            seam["scope"] = .string("both")
            seam["web_area_count"] = .int(Int64(webAreas.count))
            if !webAreas.isEmpty {
                seam["enhanced_ax_content"] = .string(hasContent ? "available" : "pending")
            }
            if !webAreas.isEmpty, !hasContent {
                seam["scope_reason"] = .string("enhanced_ax_pending")
                seam["scope_note"] = .string(
                    """
                        The app has not exposed readable renderer content yet. This is its current accessibility tree; app changes deliver new content when \
                        it becomes available.
                        """
                )
            }
            return (windowRead, seam)
        }
        guard chromium || MacChromiumAccessibility.hasWebArea(windowRead.snapshot) else {
            seam["scope"] = .string(scope == .page ? "chrome" : scope.rawValue)
            if scope == .page {
                seam["scope_reason"] = .string("not_a_chromium_window")
            }
            return (windowRead, seam)
        }
        let search = populatedWebArea(under: windowRead.root, context: context)
        guard let web = search.hit else {
            seam["scope"] = .string("chrome")
            if let (reason, explanation) = search.incomplete {
                seam["scope_reason"] = .string("web_area_search_truncated")
                seam["web_area_search_limit"] = .string(reason)
                seam["web_area_search_budget"] = .object([
                    "max_depth": .int(Int64(MacAccessibilityReader.findFirstMaxDepth)),
                    "node_budget": .int(Int64(MacAccessibilityReader.findFirstNodeBudget)),
                ])
                seam["scope_note"] = .string(
                    "\(explanation) before finding the page. This is the browser chrome, and the page may still be there unseen."
                )
            } else {
                seam["scope_reason"] = .string("no_web_area_found")
            }
            return (windowRead, seam)
        }
        if scope == .both {
            seam["scope"] = .string("both")
            seam["web_area_path"] = .array(web.path.map { .int(Int64($0)) })
            seam["scope_note"] = .string(
                "the page shares the node budget with the browser chrome in this scope — use "
                + "scope:\"page\" to spend the whole budget on the page"
            )
            return (windowRead, seam)
        }
        var pageWalk = MacAccessibilityReader.walk(
            source: accessibilitySource(context: context),
            root: web.ref,
            limits: limits
        , context: context)
        if pageWalk.truncationReasons.contains(where: { $0 == "node_cap" || $0 == "depth_cap" }),
           limits == MacAXLimits() {
            pageWalk = MacAccessibilityReader.walk(
                source: accessibilitySource(context: context),
                root: web.ref,
                limits: .deepPage
            , context: context)
            seam["deep_page_walk"] = .bool(true)
        }
        let rebased = pageWalk.rebased(at: web.path)
        let pageFocus = accessibilitySource(context: context).focusedElementPath(in: pageWalk, relativeTo: web.ref, context: context).map { web.path + $0 }
        let chromeControls = windowRead.snapshot.nodes.count { node in
            MacPerceptionCompiler.isInteractive(node.attributes)
                && !node.path.starts(with: web.path)
        }
        seam["scope"] = .string("page")
        seam["web_area_path"] = .array(web.path.map { .int(Int64($0)) })
        seam["chrome"] = .string(
            "browser chrome: toolbar + bookmarks bar, \(chromeControls) control(s) — "
            + "use app {action:\"mac.look\",args:{part:\"toolbar\"}} to inspect the toolbar"
        )
        seam["chrome_controls"] = .int(Int64(chromeControls))
        return (
            MacAXRead(
                snapshot: rebased,
                app: windowRead.app,
                rootTitle: windowRead.rootTitle,
                focusPath: pageFocus,
                root: web.ref,
                windowIdentity: windowRead.windowIdentity
            ),
            seam
        )
    }
    func populatedWebArea(under root: MacAXElementRef, context: MacOperationContext) -> MacAccessibilityReader.FindFirstResult {
        let source = accessibilitySource(context: context)
        var first: MacAccessibilityReader.FindFirstResult?
        let populated = MacAccessibilityReader.findFirst(source: source, root: root,
            maxDepth: MacAccessibilityReader.findFirstMaxDepth, nodeBudget: MacAccessibilityReader.findFirstNodeBudget,
            context: context) { ref, path, attributes in
                guard attributes.role == "AXWebArea" else { return false }
                if first == nil { first = .found(ref: ref, path: path) }
                return MacAccessibilityReader.walk(source: source, root: ref,
                    limits: MacAXLimits(maxNodes: 3, maxDepth: 4), context: context).nodes.count >= 3
            }
        if populated.hit != nil || populated == .interrupted { return populated }
        return first ?? populated
    }
    func seekScoped(
        _ read: MacAXRead,
        seek: String,
        limits: MacAXLimits,
        context: MacOperationContext
    ) -> (read: MacAXRead, seam: [String: JSONValue]) {
        guard MacChromiumAccessibility.hasWebArea(read.snapshot) || read.snapshot.truncated else {
            return (read, [:])
        }
        var words = TextNormalization.lowercasedWithCollapsedWhitespace(seek).split(separator: " ").map(String.init)
        if words.first == "the" { words.removeFirst() }
        let kindRoles: [String: Set<String>] = [
            "button": ["AXButton", "AXMenuButton", "AXPopUpButton"],
            "link": ["AXLink"],
            "tab": ["AXRadioButton", "AXTab"],
            "field": ["AXTextField", "AXSecureTextField", "AXTextArea", "AXComboBox", "AXSearchField"],
            "checkbox": ["AXCheckBox"],
            "menu": ["AXMenuButton", "AXPopUpButton", "AXMenuItem"],
            "icon": [],
        ]
        var kindWord: Set<String>?
        if words.count > 1, let kind = kindRoles[words.last ?? ""] {
            words.removeLast()
            kindWord = kind.isEmpty ? nil : kind
        }
        let roles = kindWord
        let wanted = words.joined(separator: " ")
        func names(_ attributes: MacAXAttributes) -> Bool {
            (TextNormalization.lowercasedWithCollapsedWhitespace(attributes.title ?? "") == wanted
                || TextNormalization.lowercasedWithCollapsedWhitespace(attributes.value ?? "") == wanted)
                && MacPerceptionCompiler.isInteractive(attributes)
                && roles.map { $0.contains(attributes.role) } ?? true
        }
        guard !wanted.isEmpty else { return (read, [:]) }
        let kept = MacPerceptionCompiler.compile(.init(read.snapshot),
            app: read.app, windowTitle: read.rootTitle, focusPath: read.focusPath
        ).affordances
        if kept.contains(where: { TextNormalization.lowercasedWithCollapsedWhitespace($0.label) == wanted && (roles?.contains($0.role) ?? true) }) {
            return (read, [:])
        }
        func incomplete(_ reason: String) -> (MacAXRead, [String: JSONValue]) {
            (read, ["seek": .string(seek), "seek_found": .null, "seek_reason": .string(reason)])
        }
        let source = accessibilitySource(context: context)
        let rootPath = read.snapshot.nodes.first?.path ?? []
        let hitPath: [Int]
        if let known = read.snapshot.nodes.first(where: { names($0.attributes) }),
           known.path.starts(with: rootPath) {
            hitPath = Array(known.path.dropFirst(rootPath.count))
        } else {
            let search = MacAccessibilityReader.findFirst(
                source: source,
                root: read.root,
                maxDepth: MacAXLimits.deepPageMaxDepth,
                nodeBudget: MacAXLimits.deepPageMaxNodes,
                context: context
            ) { _, _, attributes in names(attributes) }
            if let reason = search.truncationReason { return incomplete(reason) }
            guard let hit = search.hit else { return (read, ["seek": .string(seek), "seek_found": .bool(false)]) }
            hitPath = hit.path
        }
        for up in [3, 1, 0] where up <= hitPath.count {
            let prefix = Array(hitPath.dropLast(up))
            var ancestor = read.root
            for index in prefix {
                do {
                    let (children, total) = try source.checkedChildren(of: ancestor, role: nil, limit: index + 1, context: context)
                    guard children.indices.contains(index) else { return incomplete(total > index ? "ax_error" : "changed") }
                    ancestor = children[index]
                } catch {
                    let interrupted = Task.isCancelled || context.readDeadline.map { Date() >= $0 } == true
                    return incomplete(interrupted ? "interrupted" : "ax_error")
                }
            }
            let walk = MacAccessibilityReader.walk(source: source, root: ancestor, limits: limits, context: context)
            let targetPath = Array(hitPath.suffix(up))
            guard let hit = walk.nodes.first(where: { $0.path == targetPath }) else {
                if up == 0 { return incomplete(walk.truncationReasons.first ?? "changed") }
                continue
            }
            guard names(hit.attributes) else { return incomplete("changed") }
            let base = rootPath + prefix
            return (
                MacAXRead(
                    snapshot: walk.rebased(at: base),
                    app: read.app,
                    rootTitle: read.rootTitle,
                    focusPath: source.focusedElementPath(in: walk, relativeTo: ancestor, context: context).map { base + $0 },
                    root: ancestor,
                    windowIdentity: read.windowIdentity
                ),
                ["seek": .string(seek), "seek_found": .bool(true),
                 "seek_path": .array((rootPath + hitPath).map { .int(Int64($0)) })]
            )
        }
        return incomplete("changed")
    }
    static func axTruncationJSON(_ snapshot: MacAXTreeSnapshot, limits: MacAXLimits) -> [String: JSONValue] {
        let output: [String: JSONValue] = [
            "truncated": .bool(snapshot.truncated),
            "partial": .bool(snapshot.truncated),
            "truncation_reasons": .array(snapshot.truncationReasons.map { .string($0) }),
            "read_failures": .array(snapshot.readFailures.map(JSONValue.string)),
            "skipped_at_least": .int(Int64(snapshot.skippedAtLeast)),
            "max_nodes": .int(Int64(limits.maxNodes)),
            "max_depth": .int(Int64(limits.maxDepth)),
        ]
        return output.merging(snapshot.readGapsJSON) { _, gap in gap }
    }
    func handleAXTree(_ body: [String: JSONValue], context: MacOperationContext) -> MacControlResult {
        let started = now()
        guard accessibilitySource(context: context).isTrusted() else { return axUntrustedResult(action: "ax_tree") }
        let limits = Self.axLimits(from: body)
        let anchored = axSnapshot(limits: limits, context: context)
        if case .selfProcess = anchored {
            return selfInspectionResult(action: "ax_tree", started: started, context: context)
        }
        if case .rendererUnavailable(let reason) = anchored {
            return MacControlResult(ok: false, action: "ax_tree", output: .object(["message": .string(reason)]),
                error: "renderer_accessibility_unavailable", durationMs: Int(now().timeIntervalSince(started) * 1000))
        }
        guard case .read(let read) = anchored else {
            return MacControlResult(
                ok: false,
                action: "ax_tree",
                output: .object([
                    "trusted": .bool(true),
                    "status": .string("no_frontmost_window"),
                    "error": .string("no_frontmost_window"),
                ]),
                error: "no_frontmost_window",
                durationMs: Int(now().timeIntervalSince(started) * 1000)
            )
        }
        var output: [String: JSONValue] = Self.axTruncationJSON(read.snapshot, limits: limits)
        output["trusted"] = .bool(true)
        output["app"] = read.app?.toJSON() ?? .null
        output["window_title"] = read.rootTitle.map {
            MacScreenViewTextRedaction.redactedLegendString($0, valueChars: limits.valueChars)
        } ?? .null
        output["count"] = .int(Int64(read.snapshot.nodes.count))
        output["nodes"] = .array(
            MacScreenViewTextRedaction.redactedNodesJSON(
                read.snapshot.nodes,
                valueChars: limits.valueChars
            )
        )
        return MacControlResult(
            ok: true,
            action: "ax_tree",
            output: .object(output),
            error: nil,
            durationMs: Int(now().timeIntervalSince(started) * 1000)
        )
    }
}
