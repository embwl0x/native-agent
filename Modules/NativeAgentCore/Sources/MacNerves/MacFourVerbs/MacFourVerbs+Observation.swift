import Darwin
import Foundation
import CoreGraphics
import AppKit
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `MacFourVerbs+Observation.swift` | `MacFourVerbs`, `screen` (of a window named by its title when asked; it reads the window where it stands and moves nothing, and says first what `windowShown` says of it), `otherWindowsLine`, `ownWindowsLine` (the app's windows the agent opened and those whose origin is not known), `observedReply` (a drag of an identified element says how its frame moved), `visible`, `appBehindMe` |

extension MacFourVerbs {

    static func windowlessApp(_ observation: [String: JSONValue]) -> Bool {
        observation["running"] == .bool(true) && observation["windows"] == .int(0)
    }

    static func showsNoWindow(_ observation: [String: JSONValue]) -> Bool {
        windowlessApp(observation)
            || ["window_minimized", "no_window_in_app", "no_frontmost_window"].contains(string(observation["error"]) ?? "")
    }

    static func runningAppsLine(_ output: [String: JSONValue]) -> String {
        guard case .array(let running)? = output["running_apps"] else { return "" }
        let names = running.compactMap { value -> String? in
            let row = object(value)
            return string(row["name"]).map { $0 + (row["front"] == .bool(true) ? " (frontmost)" : "") }
        }
        let omitted = int(output["running_apps_omitted"]) ?? 0
        return "Running apps: " + names.joined(separator: ", ")
            + (omitted > 0 ? " (+\(omitted) more)" : "") + "\n"
    }

    static func otherWindowsLine(_ output: [String: JSONValue]) -> String {
        let titles = array(output["other_windows"]).compactMap { string($0) }
        guard !titles.isEmpty else { return "" }
        return "Also open: " + titles.joined(separator: ", ") + " (look with window:\"<title>\")\n"
    }

    static func ownWindowsLine(pid: Int32?) -> String {
        guard let pid, pid > 0 else { return "" }
        let titles = MacOwnWindows.shared.titles(pid: pid)
        guard !titles.isEmpty else { return "" }
        return [titles[.agent].map { "Windows you opened in this app: " + $0.joined(separator: ", ") + "." },
                titles[.launched].map { "You opened this app. What came up with it, new or restored from before: "
                    + $0.joined(separator: ", ") + "." }]
            .compactMap { $0 }.joined(separator: " ") + "\n"
    }

    @concurrent public func screen(part: String? = nil, app: String? = nil, window: String? = nil, structured: Bool = false, turn: Turn,
                                   context: MacOperationContext) async -> MacFourVerbsReply {
        if let part, ["menu", "menus", "menu bar"].contains(Self.normalize(part)) {
            var body: [String: JSONValue] = [:]
            if let app { body["app"] = .string(app) }
            let result: MacControlResult
            do { result = try await host.dispatch(action: "menu", body: body, turn: turn, context: context) } catch {
                return Self.unknownActionReply(error, operation: "reading that app's menu bar", app: app, readOnly: true)
            }
            guard result.ok else {
                if result.error == "app_not_running", let app {
                    let message = Self.string(Self.object(result.output)["message"]) ?? "\(app) is not running."
                    return MacFourVerbsReply(ok: true, text: message + " Nothing was launched or opened.",
                        detail: ["status": .string("ok"), "app": .string(app), "running": .bool(false)])
                }
                return MacFourVerbsReply(ok: false, text: "I couldn't read that app's menu bar: "
                    + (Self.string(Self.object(result.output)["message"]) ?? result.error ?? "the Mac refused the read") + ".",
                    detail: Self.operationDetail(result).merging(["error": .string("menu_unavailable")]) { current, _ in current })
            }
            let output = Self.object(result.output)
            let rows = Self.array(output["paths"]).compactMap { row -> String? in
                let item = Self.object(row)
                guard let path = Self.string(item["path"]) else { return nil }
                let enabled = Self.bool(item["enabled"])
                return path + (enabled == false ? "  (greyed out)" : enabled == true ? "" : "  (enabled state unavailable)")
            }
            let name = Self.string(Self.object(output["app"])["name"]) ?? "The app"
            let acting = Self.int(Self.object(output["app"])["pid"]).flatMap { pid in
                pid == 0 ? nil : MacAppActGate.actingLine(name: name, bundleIdentifier: Self.string(Self.object(output["app"])["bundle_id"]),
                    pid: Int32(clamping: pid))
            }
            var detail = output.filter { ["available", "truncated", "partial", "max_depth", "attribute_gaps"].contains($0.key) }
            detail["menu_items"] = .int(Int64(rows.count))
            let coverage: String
            switch Self.bool(output["truncated"]) {
            case .some(true): coverage = "\nThe menu read is incomplete. Other commands may be available."
            case .some(false): coverage = ""
            case nil: coverage = "\nThe menu read did not report its coverage."
            }
            return MacFourVerbsReply(
                ok: true,
                text: "\(name)'s menus, read without opening anything (press one with app mac.menu_press, or menu_press where you call it directly)"
                    + (output["enabled_state"] != nil ? "; which are greyed out is not known from here" : "")
                    + ":\n"
                    + rows.joined(separator: "\n") + coverage + (acting.map { "\n" + $0 } ?? ""),
                detail: detail
            )
        }
        let look = MacSightCaptureBinding(frameID: UUID().uuidString)
        switch await sight(part: part, app: app, window: window, observed: look, requiresWindow: false, structured: structured, turn: turn, context: context) {
        case .blind(let reply):
            return reply
        case .seen(let sighting):
            if part == nil, window == nil { turn.macActSight?.last = sighting.supplementConfirmed ? sighting : nil }
            let contentRoute = MacIntegrationID.owning(appBundleID: sighting.bundleIdentifier ?? "")
                .flatMap { [MacIntegrationID.mail: "mail.*", MacIntegrationID.messages: "messages.*", MacIntegrationID.notes: "notes.*"][$0] }
            let shown = Self.windowShown(look, app: sighting.appName, bundle: sighting.bundleIdentifier, pid: sighting.pid, context: context)
            var seen = sighting.detail
            if let pid = sighting.window?.pid { seen["window_pid"] = .int(Int64(pid)) }
            if !structured { seen["seam"] = nil }
            if case .object(var page)? = seen["native_page"], case .string(let text)? = page["text"] {
                page["text"] = .string(shown.words + text)
                seen["native_page"] = .object(page)
            }
            let openers = await onlyOpening(in: sighting, context: context)
            if !openers.isEmpty { seen["only_opens"] = .array(openers.map(JSONValue.string)) }
            return MacFourVerbsReply(
                ok: true,
                text: shown.words + sighting.render
                    + (contentRoute.map { "\nUse \($0) for content; this is only the on-screen view." } ?? "")
                    + (MacAppAbilities.line(for: sighting.bundleIdentifier, dataRoot: context.dataRoot).map { "\n" + $0 } ?? ""),
                detail: seen.merging(shown.detail) { _, new in new }.merging(MacPersonInput.idleDetail) { _, new in new }
            )
        }
    }

    static func hasMechanicalEvidence(_ detail: [String: JSONValue]) -> Bool {
        detail["verified"] == .bool(true) || detail["status"] == .string("acted_mismatch")
    }

    enum Saw: String {
        case changed, unchanged, elsewhere, now
    }

    static func saw(before: Sighting?, after: Sighting) -> Saw {
        guard let before else { return .now }
        if let was = before.pid, let now = after.pid, was != now { return .elsewhere }
        if let was = before.window?.nativeWindow, let now = after.window?.nativeWindow, was != now { return .elsewhere }
        return before.effectRender != after.effectRender ? .changed : .unchanged
    }

    static let heldDoubts: Set<String> = ["text_unchanged", "text_differs", "text_lost", "text_write_unverified", "answer_unreadable", "answer_unchanged",
                                          "dock_unanswered", "opened_behind"]
    static let sightAnswers: Set<String> = ["scroll_unread", "after_predicate_unobserved", "text_unread"]
    static let unreadChecks: Set<String> = MacScroller.unprovenReasons.union(sightAnswers)
        .union(["folder_unread", MacSavedFile.unprovenReason])
    static let beyondSight = heldDoubts.union(unreadChecks).subtracting(sightAnswers)

    static func judgedBySight(_ detail: inout [String: JSONValue], saw: Saw) -> Bool {
        detail["saw"] = .string(saw.rawValue)
        guard detail["verification"] == .string(MotorVerificationState.unverified.rawValue),
              let status = string(detail["status"]), ["acted", "acted_unobserved"].contains(status) else { return false }
        let reason = string(detail["status_reason"])
        if let reason, beyondSight.contains(reason) { return false }
        let unread = reason.map(sightAnswers.contains) == true
        guard saw != .elsewhere, !unread || saw == .changed else { return false }
        detail["status"] = .string("acted")
        if reason == "after_predicate_unobserved" { return true }
        detail["verification"] = .string(MotorVerificationState.notRequired.rawValue)
        for key in ["verified", "verification_evidence"] + (unread ? [] : ["status_note", "status_reason"]) { detail[key] = nil }
        return true
    }

    static func blindWords(_ reply: MacFourVerbsReply) -> String {
        (string(reply.detail["error"]) == "no_window_in_app" ? " " : " I couldn't take the fresh screen look. ") + reply.text
    }

    func completedObservation(_ after: Sighted?, before: Sighting?, verified: Bool,
                              imageTargeted: Bool = false, point: MacPointerPosition? = nil,
                              turn: Turn, context: MacOperationContext) {
        let handedBack = context.driver?.handedBack == true
        let sighting: Sighting? = if case .seen(let seen)? = after, !handedBack { seen } else { nil }
        context.actSight?.last = sighting
        context.movement?.saw(before, sighting)
        guard !Task.isCancelled, !context.expired, !handedBack else { return }
        if verified, context.actStepNumber == nil, !context.defersActPicture { supplementalSource?.clearActPicture() }
        switch after {
        case .seen(let seen)?:
            turn.macActSight?.last = seen.supplementConfirmed ? seen : nil
            guard !verified, !context.defersActPicture, !context.picturedLater else { return }
            let sameWindow = before?.window?.nativeWindow != nil && before?.window?.nativeWindow == seen.window?.nativeWindow
                && before?.windowFrame == seen.windowFrame
            let comparable = sameWindow && before?.window?.holds(seen.window?.document) == true
            supplementalSource?.actObserved(frameID: seen.frameId, before: comparable ? before?.maskedImage : nil,
                imageTargeted: imageTargeted, point: sameWindow ? point : nil, step: context.actStepNumber,
                failure: seen.visualFailure)
        case .blind?, nil:
            turn.macActSight?.last = nil
            if !verified, !context.defersActPicture, !context.picturedLater {
                let failure: [String: JSONValue]?
                if case .blind(let reply)? = after {
                    failure = reply.detail.merging(["message": .string(reply.text)]) { current, _ in current }
                } else { failure = nil }
                supplementalSource?.actObserved(frameID: nil, before: nil,
                    imageTargeted: imageTargeted, point: nil, step: context.actStepNumber, failure: failure)
            }
        }
    }

    func observedReply(
        result: MacControlResult,
        description: String,
        unverifiedDescription: String? = nil,
        before: Sighting?,
        afterPart: String? = nil,
        pointerTarget: String? = nil,
        pressed: ActTarget? = nil, surface: MacWindowSurface? = nil,
        imageTargeted: Bool = false, point: MacPointerPosition? = nil,
        turn: Turn, context: MacOperationContext
    ) async -> MacFourVerbsReply {
        let afterContext = context.with(\.observingActResult, true)
        let landing = context.pointerPath?.landing
        let before = landing ?? before
        let observed = await sight(part: afterPart, pid: landing?.pid, turn: turn, context: afterContext)
        let sent = context.sentInput?.words
        let unconfirmed = sent.map { $0 + "." } ?? unverifiedDescription ?? description
        switch observed {
        case .blind(let reply):
            let output = Self.object(result.output)
            completedObservation(observed, before: before, verified: Self.hasMechanicalEvidence(output),
                imageTargeted: imageTargeted, point: point, turn: turn, context: context)
            let verified = output["verified"] == .bool(true)
            let isMismatch = output["status"] == .string("acted_mismatch")
            return MacFourVerbsReply(
                ok: !isMismatch,
                text: (verified ? description : unconfirmed)
                    + (isMismatch ? Self.string(output["status_note"]).map { " " + $0 } ?? "" : "")
                    + (verified ? "" : Self.blindWords(reply)),
                detail: Self.operationDetail(result).merging(["observed_after": .bool(false)]) { current, _ in current }
            )
        case .seen(let after):
            let mechanism = Self.object(result.output)
            var detail = Self.operationDetail(result)
            detail["observed_after"] = .bool(true)
            var verdict: MacActClosedLoop.ActClassification?
            if let pointerTarget, let before {
                let inside = before.pid != nil && before.pid == after.pid
                    ? after.pointer.flatMap { pointer -> Bool? in
                        guard case .hit(let target) = Self.resolve(pointerTarget, among: after.targets),
                              let frame = target.observedFrame else { return nil }
                        return pointer.isInside(frame) && !target.excludedFrames.contains { pointer.isInside($0) }
                    } : nil
                verdict = MacActClosedLoop.verify(.pointer, pointerOnTarget: inside)
                detail["pointer_on_target"] = inside.map(JSONValue.bool) ?? .null
            } else if let pressed, let before, mechanism["verified"] != .bool(true), mechanism["hit_window_matched"] == .bool(true) {
                verdict = await Self.pressVerdict(pressed, before: before, after: after, surface: surface, context: context) {
                    if case .seen(let again) = await sight(part: nil, pid: before.pid, turn: turn,
                        context: afterContext.with(\.structuralOnlyActRead, true)),
                       let native = before.window?.nativeWindow, again.pid == before.pid, again.window?.nativeWindow == native { return again.percept }
                    return nil
                }
            }
            if let verdict { detail.merge(verdict.receipt) { _, new in new } }
            let verified = detail["verified"] == .bool(true)
            completedObservation(observed, before: before, verified: Self.hasMechanicalEvidence(detail),
                imageTargeted: imageTargeted, point: point, turn: turn, context: context)
            let saw = Self.saw(before: before, after: after)
            let judged = Self.judgedBySight(&detail, saw: saw)
            let neutral = mechanism["holding"] != nil && mechanism["holding"] != .null
                && mechanism["hand_neutral"] == .bool(true)
                ? " The held keys were released and the hand returned neutral." : ""
            let isMismatch = detail["status"] == .string("acted_mismatch")
            let said = isMismatch ? unconfirmed + (Self.string(detail["status_note"]).map { " " + $0 } ?? "")
                : verified || judged && saw == .changed || saw == .elsewhere ? description : unconfirmed
            context.actAfter?.lastRender = after.render
            let dragged = Self.dragged(after: after, path: context.pointerPath)
            if let dragged { detail["dragged"] = dragged.detail }
            return MacFourVerbsReply(
                ok: !isMismatch,
                text: said + (dragged.map { " " + $0.words } ?? "") + neutral + "\n" + after.render, detail: detail)
        }
    }

    static func dragged(after: Sighting, path: PointerPath?) -> (words: String, detail: JSONValue)? {
        guard let path, path.end != nil, let source = path.source.target,
              let moved = after.nativeTargets.values.first(where: { $0.identity == source.identity }) else { return nil }
        let was = source.frame, now = moved.frame
        let dx = Int(exactly: (now.x - was.x).rounded()), dy = Int(exactly: (now.y - was.y).rounded())
        let words: String
        if let dx, let dy {
            let shift = [dx == 0 ? nil : "\(dx.magnitude) \(dx > 0 ? "right" : "left")",
                         dy == 0 ? nil : "\(dy.magnitude) \(dy > 0 ? "down" : "up")"].compactMap { $0 }
            words = shift.isEmpty ? "It did not move" : "It moved " + shift.joined(separator: ", ")
        } else { words = "It moved" }
        let held: String? = switch (source.selected, moved.selected) {
        case (true?, true?): "still selected"
        case (_, true?): "now selected"
        case (true?, false?): "no longer selected"
        default: nil
        }
        return (words + (held.map { "; " + $0 } ?? "") + ".",
                .object(["before": was.toJSON(), "after": now.toJSON(),
                         "dx": dx.map { JSONValue.int(Int64($0)) } ?? .null, "dy": dy.map { JSONValue.int(Int64($0)) } ?? .null,
                         "selected": moved.selected.map(JSONValue.bool) ?? .null]))
    }

    static func pressVerdict(
        _ pressed: ActTarget, before: Sighting, after: Sighting, surface: MacWindowSurface?, context: MacOperationContext, again: () async -> MacLookPercept?
    ) async -> MacActClosedLoop.ActClassification {
        let seen = surface.flatMap { MacWindowSurface($0.window, context: context) }
        if let transition = surface?.change(context: context, observed: seen) {
            return MacActClosedLoop.verify(.surface(nil), transition: transition)
        }
        guard before.pid != nil, before.pid == after.pid, let native = before.window?.nativeWindow, after.window?.nativeWindow == native,
              let beforePercept = before.percept, let afterPercept = after.percept else {
            return MacActClosedLoop.verify(.surface(nil))
        }
        let frame = MacLookFrame.from(percept: beforePercept, frameId: before.frameId, capturedAt: Date(),
                                      windowTitle: beforePercept.windowTitle, caps: MacPerceptionCompiler.comparisonCaps(for: beforePercept))
        guard let entry = frame.entries[pressed.handle] else { return MacActClosedLoop.verify(.surface(nil)) }
        let diff = MacActClosedLoop.diff(before: frame, after: afterPercept,
            afterWindowTitle: afterPercept.windowTitle, afterCaps: MacPerceptionCompiler.comparisonCaps(for: afterPercept),
            beforeCoversModals: before.coversModals, afterCoversModals: after.coversModals,
            beforeSheetless: surface?.sheets?.isEmpty, afterSheetless: seen?.sheets?.isEmpty, pressedPath: entry.path)
        func texts(_ percept: MacLookPercept) -> [String: String] {
            Dictionary(percept.readouts.map { (MacLookReadoutRecord.key(handle: $0.handle, path: $0.path), $0.text) }) { first, _ in first }
        }
        var held: [String: String] = [:]
        if !diff.modalAppeared, !diff.modalDisappeared, !diff.readoutsChanged.isEmpty,
           MacActClosedLoop.pressEvidence(diff, before: frame, pressed: entry, settled: { _ in true }).readoutOnly,
           let again = await again() {
            let read = texts(afterPercept)
            held = texts(again).filter { read[$0.key] == $0.value }
        }
        return MacActClosedLoop.verify(.surface(nil), diff: diff, press: (frame, entry, { row in
            held[MacLookReadoutRecord.key(handle: row.handle, path: row.path)] != nil
        }))
    }


    enum Sighted {
        case seen(Sighting)
        case blind(MacFourVerbsReply)
    }

    struct Sighting {
        let render: String
        let windowTextComplete: Bool
        let effectRender: String
        let pointer: MacPointerPosition?
        let place: String
        let appName: String?
        let bundleIdentifier: String?
        let pid: Int32?
        let isFront: Bool
        let visibleFrame: MacAXFrame?
        let windowFrame: MacAXFrame?
        let targets: [ActTarget]
        let frameId: String
        let detail: [String: JSONValue]
        var windowKind: String? = nil
        var focusPath: [Int]? = nil
        var editableHandles: Set<String> = []
        var focusSecure: Bool = true
        var percept: MacLookPercept? = nil
        var window: MacAXWindowIdentity? = nil
        var maskedImage: CGImage? = nil
        var observation: MacSightCaptureBinding.Observation? = nil
        var supplementConfirmed = false
        var viewID: String? = nil
        var visualFailure: [String: JSONValue]? = nil
        var nativeTargets: [[Int]: NativeTarget] = [:]
        var observedText = ""
        var inputFocus: MacAXWindowIdentity.Focus? { observation?.inputFocus }

        func isCurrent(app: String?, expectedPid: Int32?, turn: Turn, context: MacOperationContext) async -> Bool {
            guard !Task.isCancelled, !context.expired, supplementConfirmed, let pid, let window, let observation, let inputFocus,
                  let native = window.nativeWindow,
                  context.actWindow?.holdsWindow(window, savedAs: context.seat?.savedAs) != false,
                  expectedPid == nil || expectedPid == pid,
                  turn.macContinuation?.isPending != true,
                  observation.handoffGeneration == MacAttentionSessionStore.shared.handoffGeneration,
                  let running = NSRunningApplication(processIdentifier: pid), !running.isTerminated,
                  running.bundleIdentifier == bundleIdentifier,
                  (0...MacLookFrameStore.ttlSeconds).contains(Date().timeIntervalSince(observation.capturedAt)),
                  await MacLookFrameStore.shared.latestFrameId(context: context) == frameId else { return false }
            if let app {
                guard case .matched(let resolved) = MacBackgroundSight.resolve(app, among: SystemMacAXElementSource().runningApps()),
                      resolved.processIdentifier == pid else { return false }
            }
            let nowFront = MacKeyFront.app()?.pid == pid
            guard nowFront == isFront, app != nil || nowFront || context.seat?.pid == pid,
                  inputFocus.window == native, window.isCurrent(context: context) else { return false }
            return MacAXWindowIdentity.Focus.read(pid: pid, context: context) == inputFocus
                && observation.handoffGeneration == MacAttentionSessionStore.shared.handoffGeneration
        }
        var coversModals: Bool { detail["seam"]?.objectValue?["covers_modals"] == .bool(true) }
    }

    struct ActTarget: Equatable {
        var actions: [String]
        let settableAttributes: [String]
        let sourceAXPath: [Int]?
        let handle: String
        var label: String?
        var aliases: [String]
        let kind: String
        let secret: Bool
        let ordinal: Int?
        let roleOrdinal: Int?
        let enabled: Bool?
        let frame: MacAXFrame?
        let observedFrame: MacAXFrame?
        let excludedFrames: [MacAXFrame]
        let viewId: String?
        let mark: Int?
        let regionOnly: Bool
        let physicalOnly: Bool
        let motionUncertain: Bool
        var placeholder: String? = nil

        var isPositional = false

        var isSupplemental: Bool { handle.isEmpty }
        var isPlaced: Bool { isSupplemental || isPositional }

        init(
            handle: String,
            label: String?,
            aliases: [String] = [],
            kind: String,
            secret: Bool = false,
            ordinal: Int?,
            roleOrdinal: Int? = nil,
            enabled: Bool?,
            frame: MacAXFrame? = nil,
            observedFrame: MacAXFrame? = nil,
            excludedFrames: [MacAXFrame] = [],
            viewId: String? = nil,
            mark: Int? = nil,
            regionOnly: Bool = false,
            physicalOnly: Bool = false,
            motionUncertain: Bool = false,
            sourceAXPath: [Int]? = nil,
            actions: [String] = [],
            settableAttributes: [String] = []
        ) {
            self.handle = handle
            self.actions = actions
            self.settableAttributes = settableAttributes
            self.sourceAXPath = sourceAXPath
            self.label = label
            self.aliases = aliases
            self.kind = kind
            self.secret = secret || MacCrossAppDrag.isSecureKind(kind)
            self.ordinal = ordinal
            self.roleOrdinal = roleOrdinal
            self.enabled = enabled
            self.frame = frame
            self.observedFrame = observedFrame ?? frame
            self.excludedFrames = excludedFrames
            self.viewId = viewId
            self.mark = mark
            self.regionOnly = regionOnly
            self.physicalOnly = physicalOnly
            self.motionUncertain = motionUncertain
        }
    }

    static func ownAppRoute(verb: String? = nil, target: String = "", text: String? = nil) -> MacFourVerbsReply {
        var input: [String: JSONValue] = ["page": .string("visible")]
        let verb = verb?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let target = target.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var executable = verb == nil
        if verb == "type", ["composer", "message", "message box", "draft"].contains(target), let text {
            input = ["action": .string("chat.draft"), "args": .object(["value": .string(text)])]
            executable = true
        } else if let verb, ["click", "navigate", "open"].contains(verb) {
            input = ["action": .string("page.show"), "args": .object(["page": .string(target)])]
            executable = true
            if ["send", "send button"].contains(target) {
                input = ["action": .string("chat.send")]
            } else if let card = ["trust", "model", "think", "context"].first(where: {
                target == $0 || target == "\($0) card"
            }) {
                input = ["action": .string("chat.open_card"), "args": .object(["card": .string(card)])]
            }
        }
        let behindApp = verb == nil ? Self.appBehindMe() : nil
        let behind = behindApp.map {
            "NativeAgent (me) is in front; the user's app behind me is \($0): mac.look {app:\"\($0)\"} reads it, with pixels:true for its picture."
        }
        return MacFourVerbsReply(
            ok: false,
            text: """
                This is my own app. Use app with the input in next_action to \
                \(executable ? "work in process" : "inspect its available controls; this gesture has no in-process equivalent"). \
                mac.look app:"NativeAgent" shows my windows.
                """,
            detail: ["status": .string("in_process_route"),
                     "execute_in_process": .bool(executable),
                     "behind": behind.map(JSONValue.string) ?? .null,
                     "behind_app": behindApp.map(JSONValue.string) ?? .null,
                     "next_action": .object(["tool": .string("app"), "input": .object(input)])]
        )
    }

    static func appBehindMe() -> String? {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        for window in windows {
            guard (window[kCGWindowLayer as String] as? Int) == 0,
                  let pid = window[kCGWindowOwnerPID as String] as? pid_t, !PersonOnlyWindows.isOwnProcess(pid),
                  let name = window[kCGWindowOwnerName as String] as? String,
                  !name.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            return name
        }
        return nil
    }

    func reacquireSight(
        for target: String,
        sighting: inout Sighting,
        turn: Turn, context: MacOperationContext, whileMissing: ([ActTarget]) -> Bool) async -> (reply: MacFourVerbsReply?, samples: Int) {
        guard Self.isPotentialDynamicVisualReference(target) else { return (nil, 0) }
        let temporal = Self.hasTemporalQualifier(target)
        let sampledApp = sighting.bundleIdentifier ?? sighting.appName
        var previousTargets = sighting.targets
        var samples = 0
        for sample in 0..<(temporal ? 3 : 1) {
            guard whileMissing(sighting.targets) else { break }
            if sample == 2, !Self.canConfirmTemporalTurn(target, previous: previousTargets, current: sighting.targets) { break }
            switch await resampleSight(temporal: temporal, expectedApp: sampledApp, turn: turn, context: context) {
            case .blind(let reply): return (reply, samples)
            case .seen(let refreshed):
                previousTargets = sighting.targets
                sighting = refreshed
                samples += 1
            }
        }
        return (nil, samples)
    }

    func resampleSight(temporal: Bool, expectedApp: String?, turn: Turn, context: MacOperationContext) async -> Sighted {
        if temporal { await clock.sleep(seconds: 0.06) }
        let observed = await sight(part: nil, turn: turn, context: context)
        if case .seen(let refreshed) = observed,
           (refreshed.bundleIdentifier ?? refreshed.appName) != expectedApp {
            return .blind(Self.motionAppChangedReply(screen: refreshed.render))
        }
        return observed
    }

    private static func motionAppChangedReply(screen: String) -> MacFourVerbsReply {
        MacFourVerbsReply(ok: false,
            text: "The app changed while I was observing motion. I haven't sent input.\n" + screen,
            detail: ["error": .string("motion_sampling_app_changed")])
    }

}
