import AppKit
import CoreGraphics
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `MacControl+SemanticLook.swift` | Admit a semantic look, rooted at a window named by its title when asked, and carry its anchored window through perception and rendering; a four-verb look names the app's other titled windows; a window that is minimized, hidden or on another Space is said to be, never read as no window; its read ends by its operation's deadline; the Dock is answered with its items by name, another windowless background app (Control Center) with the whole-desktop picture |

extension MacControl {
    func handleLook(_ body: [String: JSONValue], turn: Turn, context: MacOperationContext) async -> MacControlResult {
        await lookFrameStore.read(context: context) { await self.captureLook(body, turn: turn, context: context) }
    }
    private func captureLook(_ body: [String: JSONValue], turn: Turn, context: MacOperationContext) async -> (MacControlResult, MacLookFrame?) {
        var capturedFrame: MacLookFrame?
        let started = now()
        let grade = (body["grade"]?.stringValue ?? "look").lowercased()
        if let refused = validateLook(grade: grade, started: started, context: context) { return refused }
        var anchorPid: Int32?
        var anchoredApp: MacAXAppInfo?
        if let refused = await anchorLook(body, turn: turn, grade: grade, started: started, anchorPid: &anchorPid,
            anchoredApp: &anchoredApp, context: context) { return refused }
        let context = context.observationMode == .passive ? context
            : context.with(\.readDeadline, min(Date().addingTimeInterval(MacAXLimits.readSeconds), context.wallDate ?? .distantFuture))
        if let stared = stareLook(body, grade: grade, started: started, context: context) { return stared }
        let looking: MacLookCapture
        switch await readLookWindow(body, turn: turn, started: started, grade: grade, anchorPid: &anchorPid, anchoredApp: &anchoredApp,
            context: context) {
        case .next(let read): looking = read
        case .done(let result): return result
        }
        let read = looking.read
        let minimized = looking.minimized
        guard let read, !minimized else {
            return lookWithoutWindow(looking, titled: body["window"]?.trimmedString, context: context)
        }
        let perception = perceiveLook(looking, read: read, body: body, context: context)
        return renderLook(looking, read: read, perception: perception, body: body, capturedFrame: &capturedFrame, context: context)
    }
    private func validateLook(grade: String, started: Date, context: MacOperationContext) -> (MacControlResult, MacLookFrame?)? {
        guard ["glance", "look", "stare"].contains(grade) else {
            return (MacControlResult(
                ok: false,
                action: "look",
                output: .object([
                    "error": .string("unknown_grade"),
                    "grade": .string(grade),
                    "message": .string("grade must be one of: glance, look, stare"),
                ]),
                error: "unknown_grade",
                durationMs: Int(now().timeIntervalSince(started) * 1000)
            ), nil)
        }
        guard accessibilitySource(context: context).isTrusted() else { return (axUntrustedResult(action: "look"), nil) }
        return nil
    }
    private func anchorLook(
        _ body: [String: JSONValue], turn: Turn, grade: String, started: Date, anchorPid: inout Int32?, anchoredApp: inout MacAXAppInfo?,
        context: MacOperationContext
    ) async -> (MacControlResult, MacLookFrame?)? {
        if let bound = body["pid"]?.integerValue.flatMap(Int32.init(exactly:)) {
            guard !PersonOnlyWindows.isOwnProcess(bound),
                  let app = accessibilitySource(context: context).runningApps().first(where: { $0.processIdentifier == bound }) else {
                return (MacControlResult(ok: true, action: "look", output: .object([
                    "trusted": .bool(true), "grade": .string(grade), "status": .string("ok"), "pid": .int(Int64(bound)),
                    "running": .bool(false),
                    "message": .string("The process that was opened is no longer running, or is NativeAgent itself. Nothing was launched or opened."),
                ]), error: nil, durationMs: Int(now().timeIntervalSince(started) * 1000)), nil)
            }
            anchorPid = app.processIdentifier
            anchoredApp = app
        } else if let requested = body["app"]?.stringValue?
            .trimmingCharacters(in: .whitespacesAndNewlines), !requested.isEmpty {
            guard grade != "stare" else {
                return (MacControlResult(
                    ok: false,
                    action: "look",
                    output: .object([
                        "error": .string("background_stare_unsupported"),
                        "message": .string(
                            "A background window can be read at glance or look; stare is the "
                            + "frontmost raw tree only."
                        ),
                    ]),
                    error: "background_stare_unsupported",
                    durationMs: Int(now().timeIntervalSince(started) * 1000)
                ), nil)
            }
            let resolution = MacBackgroundSight.resolve(
                requested,
                among: accessibilitySource(context: context).runningApps()
            )
            guard case .matched(let app) = resolution else {
                let words = MacBackgroundSight.words(for: resolution, requested: requested)
                    ?? "I couldn't find a running app called \"\(requested)\"."
                if case .notRunning = resolution {
                    return (MacControlResult(
                        ok: true,
                        action: "look",
                        output: .object([
                            "trusted": .bool(true),
                            "grade": .string(grade),
                            "status": .string("ok"),
                            "app": .string(requested),
                            "requested_app": .string(requested),
                            "running": .bool(false),
                            "message": .string(words + " Nothing was launched or opened."),
                        ]),
                        error: nil,
                        durationMs: Int(now().timeIntervalSince(started) * 1000)
                    ), nil)
                }
                let code = resolution.failureCode ?? "app_not_running"
                return (MacControlResult(
                    ok: false,
                    action: "look",
                    output: .object([
                        "trusted": .bool(true),
                        "grade": .string(grade),
                        "requested_app": .string(requested),
                        "status": .string(code),
                        "error": .string(code),
                        "message": .string(words),
                    ]),
                    error: code,
                    durationMs: Int(now().timeIntervalSince(started) * 1000)
                ), nil)
            }
            anchorPid = app.processIdentifier
            anchoredApp = app
        }
        if context.observationMode != .passive {
            let pid = turn.macContinuation.flatMap { $0.isPending ? $0.app?.processIdentifier : nil }
                ?? anchorPid ?? accessibilitySource(context: context).frontmostApp()?.processIdentifier
            if let pid {
                if let refusal = await macAdmissionRefusal(pid: pid, action: "look", reading: true, context: context) { return (refusal, nil) }
                anchorPid = pid
                if grade == "stare", accessibilitySource(context: context).frontmostApp()?.processIdentifier != pid {
                    return (injectionRefusal(action: "look", error: "front_changed", status: 409), nil)
                }
            }
        }
        return nil
    }
    private func stareLook(_ body: [String: JSONValue], grade: String, started: Date, context: MacOperationContext) -> (MacControlResult, MacLookFrame?)? {
        if grade == "stare" {
            let tree = handleAXTree(body, context: context)
            var output: [String: JSONValue] = [:]
            if case .object(let object) = tree.output { output = object }
            output["grade"] = .string("stare")
            return (MacControlResult(
                ok: tree.ok,
                action: "look",
                output: .object(output),
                error: tree.error,
                durationMs: Int(now().timeIntervalSince(started) * 1000)
            ), nil)
        }
        return nil
    }
    private func readLookWindow(
        _ body: [String: JSONValue], turn: Turn, started: Date, grade: String, anchorPid: inout Int32?, anchoredApp: inout MacAXAppInfo?,
        context: MacOperationContext
    ) async -> MacLookStep<MacLookCapture> {
        guard let scope = MacLookScope.parse(body["scope"]?.stringValue) else {
            return .done((MacControlResult(
                ok: false,
                action: "look",
                output: .object([
                    "error": .string("unknown_scope"),
                    "scope": body["scope"] ?? .null,
                    "message": .string("scope must be one of: page, chrome, both"),
                ]),
                error: "unknown_scope",
                durationMs: Int(now().timeIntervalSince(started) * 1000)
            ), nil))
        }
        let limits = Self.axLimits(from: body)
        let continuation = context.observationMode == .passive ? nil
            : turn.macContinuation.flatMap { $0.isPending ? $0 : nil }
        if let continuation {
            if let refusal = continuation.refusal(context: context) {
                return .done((MacControlResult(ok: false, action: "look",
                    output: .object(continuation.refusalOutput(refusal)), error: "continuation_unavailable",
                    durationMs: 0), nil))
            }
            anchorPid = continuation.app?.processIdentifier
            anchoredApp = continuation.app
        }
        let bound = context.seat == nil ? nil : context.actWindow
        var anchorWindow = bound ?? continuation?.window
        if let title = body["window"]?.stringValue, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let owner = anchorPid ?? accessibilitySource(context: context).frontmostApp()?.processIdentifier
            guard let ownerPid = owner, let root = accessibilitySource(context: context).windowRoot(pid: ownerPid, titled: title, context: context),
                  let attributes = accessibilitySource(context: context).attributes(of: root, context: context) else {
                return .done((namedWindowMissing(title, pid: owner, started: started, context: context), nil))
            }
            let selected = MacAXWindowIdentity(pid: ownerPid, index: nil, role: attributes.role, subrole: attributes.subrole,
                title: attributes.title, frame: attributes.frame, attributeGaps: attributes.attributeGaps)
                .retainingWindow(root, in: accessibilitySource(context: context), context: context)
            if let anchorWindow, anchorWindow.nativeWindow != selected.nativeWindow || !anchorWindow.holds(selected.document) {
                return .done((injectionRefusal(action: "look", error: "continuation_target_mismatch", status: 409), nil))
            }
            anchorWindow = selected
        }
        let anchored = anchorPid != nil || anchorWindow != nil
        let observedFront = anchored ? nil : accessibilitySource(context: context).frontmostApp()
        let pid = anchorPid ?? anchorWindow?.pid ?? observedFront?.processIdentifier
        let carried = context.capture?.walked.flatMap { observed -> (read: MacAXRead, seam: [String: JSONValue])? in
            guard anchorWindow == nil, body["section"] == nil, body["window"] == nil, body["app_map"] == .bool(true), grade == "look",
                  let pid,
                  observed.read.app?.processIdentifier == pid, let window = accessibilitySource(context: context).windowRoot(pid: pid, context: context),
                  accessibilitySource(context: context).sameElement(window, observed.read.root) else { return nil }
            return observed
        }
        if let carried { context.capture?.root = carried.read.windowIdentity?.nativeWindow } else { context.capture?.walked = nil }
        let snapshotted: (read: MacAXRead?, seam: [String: JSONValue], anchor: MacAnchoredRead?) = if let carried {
            (carried.read, carried.seam, nil)
        } else {
            await lookSnapshot(limits: limits, scope: scope, pid: pid, anchored: anchored, anchorWindow: anchorWindow,
                completeWindow: body["app_map"] == .bool(true) && grade == "look", section: body["section"]?.stringValue, context: context)
        }
        var read = snapshotted.read
        var seam = snapshotted.seam
        let anchor = snapshotted.anchor
        if case .selfProcess? = anchor {
            return .done((selfInspectionResult(action: "look", started: started, context: context), nil))
        }
        if case .rendererUnavailable(let reason)? = anchor {
            return .done((MacControlResult(ok: false, action: "look", output: .object([
                "status": .string("renderer_accessibility_unavailable"),
                "message": .string(reason), "seam": .object(seam),
            ]), error: "renderer_accessibility_unavailable", durationMs: Int(now().timeIntervalSince(started) * 1000)), nil))
        }
        let minimized = seam["window_minimized"] == .bool(true)
        if body["app_map"] != .bool(true), !minimized, let seek = body["seek"]?.stringValue, let current = read {
            let found = seekScoped(current, seek: seek, limits: limits, context: context)
            read = found.read
            for (key, item) in found.seam { seam[key] = item }
        }
        seam["covers_modals"] = .bool(!minimized && read?.coversModals(in: accessibilitySource(context: context)) == true)
        let frontmostAppJSON: JSONValue = {
            guard anchoredApp != nil else { return read == nil ? observedFront?.toJSON() ?? .null : .null }
            guard let front = accessibilitySource(context: context).frontmostApp(),
                  case .object(var object) = front.toJSON() else { return .null }
            if !PersonOnlyWindows.isOwnProcess(front.processIdentifier) {
                object["window"] = accessibilityActSource(context: context).focusedWindow(pid: front.processIdentifier, context: context)?.identity.toJSON()
            }
            return .object(object)
        }()
        let runningApps = runningAppProjection(context: context)
        return .next(MacLookCapture(started: started, grade: grade, anchoredApp: anchoredApp, limits: limits, carried: carried, read: read,
            seam: seam, anchor: anchor, minimized: minimized, frontmostAppJSON: frontmostAppJSON, runningApps: runningApps))
    }

    private func shownWindowTitles(pid: Int32, except read: MacAXElementRef? = nil, context: MacOperationContext) -> [String] {
        let source = accessibilitySource(context: context)
        return source.windowRoots(pid: pid, context: context)
            .filter { window in read.map { !source.sameElement(window.ref, $0) } ?? true }
            .compactMap(\.identity.title)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map(Self.shownTitle)
    }
    static func windows<Window>(_ windows: [Window], titled wanted: String, title: (Window) -> String?) -> (found: [Window], exact: Bool) {
        func plain(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        let wanted = plain(wanted)
        guard !wanted.isEmpty else { return ([], false) }
        let titled = windows.compactMap { window in title(window).map { (window, plain($0)) } }
        let exact = titled.filter { $0.1 == wanted }
        return ((exact.isEmpty ? titled.filter { $0.1.hasPrefix(wanted) } : exact).map(\.0), !exact.isEmpty)
    }
    private func namedWindowMissing(_ title: String, pid: Int32?, started: Date, context: MacOperationContext) -> MacControlResult {
        let name = pid.flatMap { accessibilitySource(context: context).appInfo(pid: $0)?.name } ?? "The app"
        let titles = pid.map { shownWindowTitles(pid: $0, context: context) } ?? []
        let named = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if Self.windows(titles, titled: named, title: { $0 }).found.count > 1 {
            return MacControlResult(ok: false, action: "look", output: .object([
                "error": .string("window_ambiguous"), "status": .string("window_ambiguous"),
                "windows": .array(titles.map(JSONValue.string)),
                "message": .string("Several windows of \(name) are titled \"\(named)\" or begin with it: \(titles.joined(separator: ", ")). Give one's whole title. Nothing was sent.")
            ]), error: "window_ambiguous", durationMs: Int(now().timeIntervalSince(started) * 1000))
        }
        if let away = pid.flatMap(MacWindowStanding.unread), !Self.windows(Array(away.titles), titled: named, title: { $0 }).found.isEmpty {
            return MacControlResult(ok: false, action: "look", output: .object([
                "error": .string("window_other_space"), "status": .string("window_other_space"), "window": .string(named),
                "window_state": .string(away.place.rawValue),
                "message": .string("\(name)'s window \"\(named)\" is on another Space, and cannot be read from this one. Nothing was moved. "
                    + "mac.go name:\"\(name)\" front:true goes to \(name)'s Space."),
            ]), error: "window_other_space", durationMs: Int(now().timeIntervalSince(started) * 1000))
        }
        return MacControlResult(ok: false, action: "look", output: .object([
            "error": .string("window_not_found"), "status": .string("window_not_found"),
            "window": .string(named), "windows": .array(titles.map(JSONValue.string)),
            "message": .string("\(name) has no window titled \"\(named)\" or beginning with it. "
                + (titles.isEmpty ? "It has no titled window." : "Its windows: " + titles.joined(separator: ", ") + ".")
                + " Nothing was read."),
        ]), error: "window_not_found", durationMs: Int(now().timeIntervalSince(started) * 1000))
    }
    private func lookWithoutWindow(_ looking: MacLookCapture, titled: String?, context: MacOperationContext) -> (MacControlResult, MacLookFrame?) {
        let started = looking.started
        let grade = looking.grade
        let anchoredApp = looking.anchoredApp
        let read = looking.read
        let anchor = looking.anchor
        let minimized = looking.minimized
        let frontmostAppJSON = looking.frontmostAppJSON
        let runningApps = looking.runningApps
        let covered = MacScreenLock.blocksAccess()
        let status = covered ? "display_obstructed"
            : minimized ? "window_minimized"
            : anchoredApp == nil ? "no_frontmost_window" : "no_window_in_app"
        var output: [String: JSONValue] = [
            "trusted": .bool(true),
            "grade": .string(grade),
            "status": .string(status),
            "error": .string(status),
        ].merging(runningApps) { _, new in new }
        if context.readDeadline.map({ Date() >= $0 }) == true {
            output["message"] = .string("partial: budget reached; no readable accessibility content arrived within the read budget.")
            return (MacControlResult(ok: false, action: "look", output: .object(output), error: "time_budget",
                durationMs: Int(now().timeIntervalSince(started) * 1000)), nil)
        }
        if !covered, !minimized, case .windowDrifted(let reason)? = anchor {
            output["status"] = .string("observation_changed")
            output["error"] = .string("observation_changed")
            output["message"] = .string("The requested window changed while it was being read (\(reason)); no empty-window observation was established.")
            return (MacControlResult(ok: false, action: "look", output: .object(output), error: "observation_changed",
                durationMs: Int(now().timeIntervalSince(started) * 1000)), nil)
        }
        if covered {
            output["message"] = .string(MacScreenLock.reply)
        } else if minimized {
            let name = anchoredApp?.name ?? read?.app?.name ?? "The app"
            output["requested_app"] = .string(name)
            output["frontmost_app"] = frontmostAppJSON
            output["window_state"] = .string(MacWindowStanding.Place.minimized.rawValue)
            let back = titled.map { "\(name)'s window \"\($0)\" is minimized, so it was not read. Pressing its title in \(name)'s Window menu brings it back. " }
                ?? "\(name)'s window is minimized, so it was not read. mac.go name:\"\(name)\" front:true brings it back when the task authorizes bringing it forward. "
            output["message"] = .string(
                back + "Its menu bar still works: mac.act app:\"\(name)\" target:\"File > New\" makes a new window."
            )
        } else if anchoredApp == nil, frontmostAppJSON != .null {
            output["frontmost_app"] = frontmostAppJSON
        } else if let anchoredApp, case .windowGone? = anchor {
            output["requested_app"] = .string(anchoredApp.name)
            output["frontmost_app"] = frontmostAppJSON
            output["message"] = .string("The requested \(anchoredApp.name) window is gone; no other window was read.")
        } else if let anchoredApp {
            output["requested_app"] = .string(anchoredApp.name)
            output["frontmost_app"] = frontmostAppJSON
            output["status"] = .string("ok")
            output.removeValue(forKey: "error")
            output["app"] = .string(anchoredApp.name)
            let running = accessibilitySource(context: context).runningApps().contains { $0.processIdentifier == anchoredApp.processIdentifier }
            output["running"] = .bool(running)
            if running { output["windows"] = .int(0) }
            let away = running ? MacWindowStanding.unread(pid: anchoredApp.processIdentifier) : nil
            output["window_state"] = away.map { .string($0.place.rawValue) }
            let reading = running ? Self.awayWords(away, app: anchoredApp.name) ?? "\(anchoredApp.name) is running with no readable window. "
                : "\(anchoredApp.name) is no longer running. "
            let menuReading = running ? menuBarReading(pid: anchoredApp.processIdentifier, context: context) : nil
            let menus = menuReading.map { MacMenuBar.topLevelNames($0.items) } ?? []
            if let menuReading { output["menu_coverage"] = MacMenuBar.json(menuReading, statesKnown: false, depth: 1) }
            if !menus.isEmpty { output["menus"] = .array(menus.map(JSONValue.string)) }
            let surface = !running ? "" : anchoredApp.bundleIdentifier == MacDockItems.bundleIdentifier
                ? MacDockItems.spoken(context: context) + " "
                : NSRunningApplication(processIdentifier: anchoredApp.processIdentifier)?.activationPolicy == .regular ? ""
                : "What it shows (a menu-bar icon, a panel) is on a whole-desktop picture: take mac.screen pixels:true "
                    + "with nothing named and act at its point. "
            output["message"] = .string(
                reading
                + (menuReading?.unavailable.map { "Its menu bar is unavailable: \($0). " }
                   ?? (menus.isEmpty ? "" : "Its observed menu bar: " + menus.joined(separator: " · ") + ". "))
                + surface + "Nothing was opened."
                + (running ? " " + MacAppActGate.actingLine(name: anchoredApp.name, bundleIdentifier: anchoredApp.bundleIdentifier,
                    pid: anchoredApp.processIdentifier) : "")
            )
        }
        let emptyObservation = output["status"] == .string("ok")
        return (MacControlResult(
            ok: emptyObservation,
            action: "look",
            output: .object(output),
            error: emptyObservation ? nil : status,
            durationMs: Int(now().timeIntervalSince(started) * 1000)
        ), nil)
    }
    private static func awayWords(_ away: (place: MacWindowStanding.Place, titles: [String])?, app: String) -> String? {
        guard let away else { return nil }
        let forward = "mac.go name:\"\(app)\" front:true"
        guard away.place == .otherSpace else { return "\(app) is hidden and shows no window to read while it is. \(forward) shows it. " }
        let titles = away.titles.map(shownTitle)
        return "\(app)'s windows are on another Space and cannot be read from this one"
            + (titles.isEmpty ? "" : ": " + titles.joined(separator: ", ")) + ". \(forward) goes there. "
    }
    private static func shownTitle(_ title: String) -> String {
        if case .string(let shown) = MacScreenViewTextRedaction.redactedLegendString(title, valueChars: MacAXLimits.hardValueChars) { return shown }
        return "(a protected title)"
    }
    private func perceiveLook(_ looking: MacLookCapture, read: MacAXRead, body: [String: JSONValue], context: MacOperationContext) -> MacLookPerception {
        let fourVerbs = body["app_map"] == .bool(true) && looking.grade == "look"
        var seam = looking.seam
        seam.merge(read.snapshot.readGapsJSON) { _, gap in gap }
        let reading = MacPerceptionCompiler.Reading(read.snapshot)
        let percept = (looking.carried == nil ? nil : context.capture?.percept) ?? MacPerceptionCompiler.compile(reading,
            app: read.app, windowTitle: read.rootTitle, focusPath: read.focusPath,
            maxAffordances: body["max_affordances"]?.integerValue.flatMap(Int.init(exactly:)) ?? MacPerceptionCompiler.maxAffordances,
            uncapped: fourVerbs)
        let needsMaterial = fourVerbs && (seam["chromium_family"] == .bool(true) || body["sense_material"] == .bool(true))
        let captureTree = fourVerbs && context.appCapture != nil && read.app?.bundleIdentifier != nil
        let redactedNodes = needsMaterial || captureTree ? read.snapshot.nodes.map {
            JSONValue.object(MacScreenViewTextRedaction.redactedNodeFields($0, valueChars: .max, context: reading.secretContext))
        } : nil
        if fourVerbs, read.section == nil, !read.snapshot.truncationReasons.contains("time_budget") {
            context.capture?.walked = (read, seam)
        }
        let accessibility: [String: JSONValue]? = redactedNodes.map { nodes in
            let snapshot = read.snapshot
            return [
                "nodes": .array(nodes), "count": .int(Int64(nodes.count)),
                "truncated": .bool(snapshot.truncated),
                "truncation_reasons": .array(snapshot.truncationReasons.map(JSONValue.string)),
                "skipped_at_least": .int(Int64(snapshot.skippedAtLeast)),
            ]
        }
        let material = needsMaterial ? accessibility.map(JSONValue.object) : nil
        let windowKind = fourVerbs
            ? MacKnownControl.windowKind(role: read.windowIdentity?.role, subrole: read.windowIdentity?.subrole)
            : nil
        let capturedAt = now()
        if let capture = context.capture {
            if fourVerbs, let source = accessibilitySource(context: context) as? SystemMacAXElementSource {
                capture.nativeTargets = Dictionary(read.snapshot.nodes.compactMap { node in
                    guard let element = node.element.flatMap(source.element), let frame = node.attributes.frame else { return nil }
                    return (node.path, MacFourVerbs.NativeTarget(identity: .init(element: element), frame: frame,
                        role: node.attributes.role, label: node.attributes.title, selected: node.attributes.selected))
                }, uniquingKeysWith: { first, _ in first })
                capture.page = MacWindowPage(read, source: source)
            }
            let generation = MacAttentionSessionStore.shared.handoffGeneration
            capture.observation = MacSightCaptureBinding.Observation(capturedAt: capturedAt,
                inputFocus: read.app.flatMap { MacAXWindowIdentity.Focus.read(pid: $0.processIdentifier, context: context) },
                handoffGeneration: generation)
        }
        let frameId = context.capture?.frameID ?? UUID().uuidString
        let dependency = JSONValue.object(["app": read.app?.toJSON() ?? .null, "window": read.windowIdentity?.toJSON() ?? .null])
        context.recording { [readContent = context.readContent] in
            readContent?.record(.string(frameId), content: .string("<frame>"))
            readContent?.depend(on: dependency)
        }
        let capturedControls = captureTree ? percept.controlJSON : nil
        if let capturedControls, let capture = context.appCapture, let bundle = read.app?.bundleIdentifier, var tree = accessibility {
            tree["seam"] = .object(seam)
            tree["frame_id"] = .string(frameId)
            tree["app_bundle_id"] = .string(bundle)
            tree["affordances"] = .array(capturedControls)
            tree["window_identity"] = read.windowIdentity?.toJSON()
            tree["renderer_wait_note"] = seam["renderer_wait_note"]
            let seen = JSONValue.object(tree)
            context.recording { capture.record(bundleID: bundle, tree: seen) }
        }
        looking.seam = seam
        return MacLookPerception(percept: percept, fourVerbs: fourVerbs, reading: reading, redactedNodes: redactedNodes,
            capturedControls: capturedControls, material: material, windowKind: windowKind, capturedAt: capturedAt, frameId: frameId)
    }
    private func renderLook(
        _ looking: MacLookCapture, read: MacAXRead, perception: MacLookPerception, body: [String: JSONValue],
        capturedFrame: inout MacLookFrame?, context: MacOperationContext
    ) -> (MacControlResult, MacLookFrame?) {
        let started = looking.started
        let grade = looking.grade
        let anchoredApp = looking.anchoredApp
        let limits = looking.limits
        let percept = perception.percept
        let fourVerbs = perception.fourVerbs
        let capturedAt = perception.capturedAt
        let frameId = perception.frameId
        let nativePage: NativePage?
        let nativePageBlocks: JSONValue?
        let unreadableEditorCount: Int
        let menuReading = fourVerbs ? read.app.map { menuBarReading(pid: $0.processIdentifier, context: context) } : nil
        do {
            if fourVerbs {
                let compilation = try MacScreenPageCompiler.compile(perception.reading, redactedNodes: perception.redactedNodes,
                    percept: percept, frameID: frameId,
                    isFront: anchoredApp.map { accessibilitySource(context: context).frontmostApp()?.processIdentifier == $0.processIdentifier } ?? true,
                    menuReading: menuReading,
                    settableAttributes: { node in node.element.map { accessibilitySource(context: context).settableAttributes(of: $0, context: context) }
                        ?? [] })
                nativePage = compilation.page
                nativePageBlocks = compilation.blocks
                unreadableEditorCount = compilation.unreadableEditorCount
            } else { nativePage = nil; nativePageBlocks = nil; unreadableEditorCount = 0 }
        } catch {
            return (MacControlResult(ok: false, action: "look",
                output: .object(["message": .string("The native screen page could not be compiled: \(error.localizedDescription)")]),
                error: "screen_page_unavailable", durationMs: Int(now().timeIntervalSince(started) * 1000)), nil)
        }
        let captureStamp = JSONValue.string(NativeTimestampFormat.plainZulu(capturedAt))
        var envelope = lookEnvelope(looking, read: read, perception: perception, captureStamp: captureStamp,
            nativePageBlocks: nativePageBlocks, context: context)
        let display = percept.displayReadouts()
        envelope["glance"] = .string(percept.glanceLine(leading: display.rows.first))
        if unreadableEditorCount > 0 { envelope["unreadable_editor_count"] = .int(Int64(unreadableEditorCount)) }
        if menuReading?.incomplete == true { envelope["menu_incomplete"] = .bool(true) }
        let rendering: JSONValue?
        do {
            rendering = grade == "look"
                ? try percept.lookJSON(display: display, controls: perception.capturedControls ?? percept.controlJSON,
                    byteBudget: fourVerbs ? nil : MacPerceptionCompiler.lookByteBudget,
                    envelope: { envelope.merging($0) { _, look in look } })
                : nil
        } catch {
            return (MacControlResult(ok: false, action: "look",
                output: .object(["error": .string("look_encoding_failed"),
                    "message": .string(
                        """
                            The screen reading could not be encoded: \(error.localizedDescription). Read the screen again after repairing the source value; no \
                            frame was published.
                            """)]),
                error: "look_encoding_failed", durationMs: Int(now().timeIntervalSince(started) * 1000)), nil)
        }
        var output = envelope
        if case .object(let rendered)? = rendering { output = rendered }
        let renderedRows: Int? = rendering.map { rendering in
            if case .object(let object) = rendering,
               case .array(let rows)? = object["affordances"] { return rows.count }
            return 0
        }
        capturedFrame = MacLookFrame.from(
            percept: percept,
            frameId: frameId,
            capturedAt: capturedAt,
            windowTitle: read.rootTitle,
            rendered: renderedRows,
            windowIdentity: read.windowIdentity,
            caps: MacPerceptionCompiler.comparisonCaps(
                for: percept, renderedAffordances: renderedRows,
                maxAffordances: fourVerbs ? nil : body["max_affordances"]?.integerValue.flatMap(Int.init(exactly:))
                    ?? MacPerceptionCompiler.maxAffordances,
                maxNodes: fourVerbs ? nil : limits.maxNodes,
                maxDepth: fourVerbs ? nil : limits.maxDepth
            ),
            completeWindow: fourVerbs
        )
        if perception.capturedControls == nil, let bundle = read.app?.bundleIdentifier, let retained = context.appCapture {
            let affordances = output["affordances"] ?? .array([])
            context.recording { retained.augment(bundleID: bundle, fields: ["affordances": affordances]) }
        }
        if fourVerbs { context.capture?.percept = percept; context.capture?.window = read.windowIdentity }
        guard let observedApp = read.app,
              accessibilitySource(context: context).appInfo(pid: observedApp.processIdentifier) == observedApp else {
            return (MacControlResult(ok: false, action: "look", output: .object([
                "frame_id": .null, "message": .string("The observed app is no longer available; no frame was published."),
            ]), error: "app_gone", durationMs: Int(now().timeIntervalSince(started) * 1000)), nil)
        }
        return (MacControlResult(
            ok: true,
            action: "look",
            output: .object(output),
            error: nil,
            durationMs: Int(now().timeIntervalSince(started) * 1000),
            nativePage: nativePage
        ), capturedFrame)
    }
    private func lookEnvelope(
        _ looking: MacLookCapture, read: MacAXRead, perception: MacLookPerception, captureStamp: JSONValue,
        nativePageBlocks: JSONValue?, context: MacOperationContext
    ) -> [String: JSONValue] {
        let grade = looking.grade
        let seam = looking.seam
        let anchoredApp = looking.anchoredApp
        let frontmostAppJSON = looking.frontmostAppJSON
        let limits = looking.limits
        let runningApps = looking.runningApps
        let percept = perception.percept
        let windowKind = perception.windowKind
        let frameId = perception.frameId
        context.recording { [readContent = context.readContent] in
            readContent?.record(.object(["frame_id": .string(frameId), "captured_at": captureStamp]),
                content: .object(["frame_id": .string(frameId)]))
        }
        var output: [String: JSONValue] = [
            "trusted": .bool(true),
            "grade": .string(grade),
            "frame_id": .string(frameId),
            "partial": .bool(percept.truncated),
            "captured_at": captureStamp,
            "frame_ttl_seconds": .int(Int64(MacLookFrameStore.ttlSeconds)),
            "seam": .object(seam),
            "front": .bool(
                anchoredApp.map {
                    accessibilitySource(context: context).frontmostApp()?.processIdentifier == $0.processIdentifier
                } ?? true
            ),
            "anchored": .bool(anchoredApp != nil),
            "frontmost_app": frontmostAppJSON,
            "limits": .object([
                "max_nodes": .int(Int64(limits.maxNodes)),
                "max_depth": .int(Int64(limits.maxDepth)),
                "hard_max_nodes": .int(Int64(MacAXLimits.hardMaxNodes)),
                "hard_max_depth": .int(Int64(MacAXLimits.hardMaxDepth)),
            ]),
        ].merging(runningApps) { _, new in new }
        if let windowFrame = read.windowIdentity?.frame {
            output["window_frame"] = windowFrame.toJSON()
        }
        if let identity = read.windowIdentity { output["window_identity"] = identity.toJSON() }
        if perception.fourVerbs, let pid = read.app?.processIdentifier {
            let others = shownWindowTitles(pid: pid, except: read.root, context: context)
            if !others.isEmpty { output["other_windows"] = .array(others.map(JSONValue.string)) }
        }
        if let material = perception.material { output["accessibility"] = material }
        if let windowKind { output["window_kind"] = .string(windowKind) }
        if let nativePageBlocks { output["native_page_blocks"] = nativePageBlocks }
        if grade == "glance" {
            output["addressable_handles"] = .int(Int64(percept.affordances.count))
            output["how_to_read"] = .string(
                "One summary line; this frame has \(percept.affordances.count) labeled controls. "
                + "Use app {action:\"mac.look\",args:{part:\"controls\"}} to inspect controls, or mac.read for document text."
            )
        } else if grade == "look" {
            output["how_to_read"] = .string(
                "`affordances` are the things you can act on, each with a stable `handle` for "
                + "THIS frame_id; `path` records observed topology. Unknown or drifted handles require a fresh look. `unlabeled` counts the "
                + "interactive controls the app publishes no name for — they exist, they are "
                + "just unnamed. `readouts` are the read-only values on screen (a total, a "
                + "display, a status line) — what you can READ without touching anything. "
                + "Handles are valid only for the latest frame; take another look "
                + "if the screen may have changed."
            )
        }
        return output
    }
}

private enum MacLookStep<Value> {
    case next(Value)
    case done((MacControlResult, MacLookFrame?))
}

private final class MacLookCapture {
    let started: Date
    let grade: String
    let anchoredApp: MacAXAppInfo?
    let limits: MacAXLimits
    let carried: (read: MacAXRead, seam: [String: JSONValue])?
    let read: MacAXRead?
    var seam: [String: JSONValue]
    let anchor: MacControl.MacAnchoredRead?
    let minimized: Bool
    let frontmostAppJSON: JSONValue
    let runningApps: [String: JSONValue]

    init(started: Date, grade: String, anchoredApp: MacAXAppInfo?, limits: MacAXLimits, carried: (read: MacAXRead, seam: [String: JSONValue])?,
         read: MacAXRead?, seam: [String: JSONValue], anchor: MacControl.MacAnchoredRead?, minimized: Bool, frontmostAppJSON: JSONValue,
         runningApps: [String: JSONValue]) {
        self.started = started
        self.grade = grade
        self.anchoredApp = anchoredApp
        self.limits = limits
        self.carried = carried
        self.read = read
        self.seam = seam
        self.anchor = anchor
        self.minimized = minimized
        self.frontmostAppJSON = frontmostAppJSON
        self.runningApps = runningApps
    }
}

private struct MacLookPerception {
    let percept: MacLookPercept
    let fourVerbs: Bool
    let reading: MacPerceptionCompiler.Reading
    let redactedNodes: [JSONValue]?
    let capturedControls: [JSONValue]?
    let material: JSONValue?
    let windowKind: String?
    let capturedAt: Date
    let frameId: String
}
