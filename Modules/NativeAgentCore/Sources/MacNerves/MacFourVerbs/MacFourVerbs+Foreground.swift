import AppKit
import CoreGraphics
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import Synchronization
// Blueprint: | `MacFourVerbs+Foreground.swift` | `MacFourVerbs`, `FrontExpectation`, `actBroughtForward`: an act whose app is not open opens it behind through go's application opening and acts on the verified landing, and an act in a named window reads that window first, `settlementDispatch`, `missBeforeRaise` |

extension MacFourVerbs {
    typealias FrontExpectation = (pid: Int32, frame: MacAXFrame?)

    func settlementDispatch(action: String, body: [String: JSONValue], turn: Turn, context: MacOperationContext) async -> MacControlResult? {
        let driver = context.driver?.settlementBinding()
        let restoration = context.restoring
        return await settle {
            let context = context.settling()
            return await context.holding(\.restoring, restoration) { context in
                await context.holding(\.driver, driver) { context in
                    do { return try await host.dispatch(action: action, body: body, turn: turn, context: context) }
                    catch {
                        return MacControlResult(ok: false, action: action,
                            output: .object(["status": .string("settlement_failed"),
                                             "message": .string(error.localizedDescription)]),
                            error: error.localizedDescription, durationMs: 0)
                    }
                }
            }
        }
    }

    static func frontDuringAct(_ text: String) -> String {
        text.replacingOccurrences(of: " · FRONT", with: " · in front during the act")
            .replacingOccurrences(of: " (frontmost)", with: " (in front during the act)")
    }

    static func menuOpen(pid: Int32) -> Bool {
        let level = Int(CGWindowLevelForKey(.popUpMenuWindow))
        return SystemMacVisualObstructionProbe.windows().contains { $0.ownerPID == pid && $0.layer == level }
    }

    private static func restoreHeldFront(turn: Turn, closing: Bool) async -> (name: String, failure: String?)? {
        guard let part = turn.macForeground, part.state.withLock({ state in
            if closing { state.closed = true }
            return state.lease != nil
        }) else { return nil }
        return await settle { () -> (name: String, failure: String?)? in
            guard await MacActSerial.shared.acquire(context: MacOperationContext(dataRoot: turn.dataRoot)) else { return nil }
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
            let held = part.state.withLock { state -> MacForegroundPart.Lease? in
                guard let held = state.lease, closing || front != nil else { return nil }
                if !closing, front == held.target, Self.menuOpen(pid: held.target) { return nil }
                return held
            }
            let restored: (String, String?)? = await {
                guard let held else { return nil }
                let app = held.snapshot.app
                guard let front else { return (app.name, "The frontmost app could not be read.") }
                guard front == held.target, let host = held.context.foregroundRestoreHost else { return nil }
                do {
                    let verbs = MacFourVerbs(host: try await host())
                    let context = held.context.with(\.restoring, held.snapshot).with(\.requiredFrontPid, held.target)
                    let body: [String: JSONValue] = ["pid": .int(Int64(app.processIdentifier))]
                    let result = await verbs.settlementDispatch(action: "focus_app", body: body, turn: turn, context: context)
                    let readback = Self.object(result?.output)["foreground_readback"]?.objectValue
                    let restored = result?.ok == true && readback?["matches"] == .bool(true)
                    let diagnostic = result?.output.objectValue?["diagnostic"]?.stringValue
                    return (app.name, restored ? nil : (diagnostic ?? result?.error ?? "Foreground readback did not confirm the restore."))
                } catch { return (app.name, error.localizedDescription) }
            }()
            if held != nil { part.state.withLock { $0.lease = nil } }
            await MacActSerial.shared.release()
            return restored
        }
    }

    package static func settleHeldFront(turn: Turn) async {
        if let (name, failure) = await restoreHeldFront(turn: turn, closing: true), let failure {
            ModuleLog.app("The turn's foreground restore to %@ could not be confirmed. %@", name, failure)
        }
    }

    public func returningHeldFront(_ reply: MacFourVerbsReply, turn: Turn) async -> MacFourVerbsReply {
        guard let (name, failure) = await Self.restoreHeldFront(turn: turn, closing: false) else { return reply }
        let back = failure == nil
        let note = failure.map { "The menu closed. The foreground restore to \(name) could not be confirmed. \($0)" }
            ?? "The menu closed. Put \(name) back in front."
        return MacFourVerbsReply(ok: reply.ok,
            text: note + "\n" + (back ? Self.frontDuringAct(reply.text) : reply.text),
            detail: reply.detail.merging(["owner_front_restored": .bool(back), "restore_target": .string(name)]) { _, new in new })
    }

    func actBroughtForward(
        app: String,
        window: String? = nil,
        seek: String,
        menuOrKey: Bool,
        raise: Bool,
        open: (() async -> AppOpening)?,
        missBefore: (Sighting?) async -> MacFourVerbsReply?,
        inBack: (String, Sighting?) async -> MacFourVerbsReply,
        turn: Turn, context: MacOperationContext, run: (FrontExpectation?, Sighting?) async -> MacFourVerbsReply) async -> MacFourVerbsReply {
        var anchored: Sighting?
        var windowless: MacFourVerbsReply?
        let capture = MacSightCaptureBinding(frameID: UUID().uuidString)
        let observed: Sighted
        if window == nil, let held = await turn.macActSight?.take(app: app, expectedPid: nil, turn: turn, context: context),
           held.isFront || !raise {
            observed = .seen(held)
        } else {
            observed = await sight(part: nil, app: app, window: window, seek: seek, observed: capture, turn: turn, context: context)
        }
        switch observed {
        case .blind(let reply):
            if reply.detail["error"] == .string("app_not_running"), let open {
                let opening = await open()
                guard let landed = opening.landed else {
                    guard opening.reply.ok else { return opening.reply }
                    return MacFourVerbsReply(ok: false,
                        text: opening.reply.text + "\nThe act did not run: I could not confirm the app I opened is the one running.",
                        detail: opening.reply.detail.merging(["error": .string("open_unverified")]) { current, _ in current })
                }
                let acted = await actBroughtForward(app: landed.bundle, window: window, seek: seek, menuOrKey: menuOrKey, raise: raise, open: nil,
                    missBefore: missBefore, inBack: inBack, turn: turn, context: context, run: run)
                guard landed.launched else { return acted }
                let name = Self.string(opening.reply.detail["matched_name"]) ?? app
                var detail = acted.detail
                detail["opened_first"] = .string(name)
                return MacFourVerbsReply(ok: acted.ok, text: "Opened \(name) first.\n" + acted.text, detail: detail)
            }
            if reply.detail["error"] == .string("app_busy") { return reply }
            if reply.detail["error"] == .string("renderer_accessibility_unavailable"), context.actReadRetry?.attempted == true { return reply }
            let front = Self.object(reply.detail["frontmost_app"])
            let frontName = Self.string(front["name"])
            let inFront = frontName != nil && frontName == Self.string(reply.detail["requested_app"])
            guard raise || inFront else { return await inBack(app, nil) }
            guard menuOrKey, Self.windowlessApp(reply.detail) else { return reply }
            if let miss = await missBefore(nil) { return miss }
            if inFront, let pid = Self.int(front["pid"]).flatMap(Int32.init(exactly:)) { return await run((pid, nil), nil) }
            windowless = reply
        case .seen(let hit): anchored = hit
        }
        if let anchored, !anchored.isFront, !raise { return await inBack(app, anchored) }
        let appName = anchored?.appName ?? app
        func stamped(_ reply: MacFourVerbsReply, note: String?, _ extra: [String: JSONValue]) -> MacFourVerbsReply {
            MacFourVerbsReply(
                ok: reply.ok,
                text: note.map { $0 + "\n" + reply.text } ?? reply.text,
                detail: reply.detail.merging(extra) { _, new in new }
            )
        }
        if let anchored, anchored.pid == nil {
            return MacFourVerbsReply(
                ok: false,
                text: "I can't tell which process \(appName) is, so I won't bring it forward. Nothing moved.",
                detail: ["error": .string("front_unknown"), "owner_front_changed": .bool(false)]
            )
        }
        if let anchored, anchored.isFront, let targetPid = anchored.pid {
            let reply = await run((targetPid, anchored.windowFrame), anchored)
            return stamped(reply, note: nil, ["owner_front_changed": .bool(
                Self.bool(reply.detail["owner_front_changed"]) == true
                    || Self.string(reply.detail["error"]) == "owner_changed_apps"
            )])
        }
        guard let lease = capture.foreground else {
            if let windowless { return windowless }
            return MacFourVerbsReply(
                ok: false,
                text: "I can't tell which app is in front, so I won't bring \(appName) forward — I couldn't put it back. Nothing moved.",
                detail: ["error": .string("front_unknown"), "owner_front_changed": .bool(false)]
            )
        }
        let previous = (name: lease.app.name, pid: lease.app.processIdentifier)
        if let anchored, let miss = await missBefore(anchored) { return miss }
        guard await MacActSerial.shared.claimForeground(for: turn.macForeground) else {
            return .init(ok: false, text: "Another turn is holding the foreground for an open menu. Nothing moved.",
                detail: ["error": .string("foreground_held"), "effects": .string("none")])
        }
        let startedAt = clock.monotonicSeconds()
        func restore() async -> (String, [String: JSONValue]) {
            let elapsed = clock.monotonicSeconds() - startedAt
            let result = await context.holding(\.restoring, lease) {
                context in await settlementDispatch(action: "focus_app", body: ["pid": .int(Int64(previous.pid))], turn: turn, context: context)
            }
            let output = Self.object(result?.output)
            let readback = output["foreground_readback"] ?? .object([
                "expected": .object(["pid": .int(Int64(previous.pid)), "app": .string(previous.name)]),
                "reason": .string(result?.error ?? "The foreground settlement returned no read."),
                "left_behind": .object(["documents": .string("unknown"), "autosaves": .string("unknown")]),
            ])
            let matches = readback.objectValue?["matches"]?.boolValue
            let extra: [String: JSONValue] = [
                "restore_target": .string(previous.name),
                "foreground_readback": readback,
                "front_seconds": .int(Int64(elapsed.rounded())),
            ]
            let diagnostic = Self.string(output["diagnostic"]).map { " " + $0 } ?? ""
            if matches == true { return ("Put \(previous.name) back in front and checked its focus.", extra) }
            if matches == false { return ("The foreground read showed another app or window." + diagnostic, extra) }
            return ("The foreground restore to \(previous.name) could not be confirmed." + diagnostic, extra)
        }
        let focusBody: [String: JSONValue]
        if let anchored, let targetPid = anchored.pid {
            focusBody = ["pid": .int(Int64(targetPid)), "frame_id": .string(anchored.frameId)]
        } else { focusBody = ["app": .string(app)] }
        let raised = try? await host.dispatch(action: "focus_app", body: focusBody, turn: turn, context: context)
        let raisedOutput = Self.object(raised?.output)
        if let raised, let error = raised.error, error.hasPrefix("human_takeover:") {
            return MacFourVerbsReply(ok: false, text: error,
                detail: Self.operationDetail(raised).merging(["error": .string(error)]) { _, new in new })
        }
        if let raised, raised.error == MacControl.personActive {
            let touched = raisedOutput["effects"] != .string("none")
            return MacFourVerbsReply(ok: false, text: Self.string(raisedOutput["guidance"]) ?? MacControl.personActive,
                detail: Self.operationDetail(raised).merging(["error": .string(MacControl.personActive),
                    "owner_front_changed": .bool(raisedOutput["frontmost_pid_matches"] == .bool(true)),
                    "effects": .string(touched ? "unknown" : "none"), "effects_may_have_occurred": .bool(touched)]) { _, new in new })
        }
        let targetPid = anchored?.pid ?? Self.int(raisedOutput["process_identifier"]).flatMap(Int32.init(exactly:))
        guard raised?.ok == true, let targetPid else {
            let (words, extra) = await restore()
            if let windowless { return stamped(windowless, note: words, extra) }
            let windowChanged = Self.string(raisedOutput["status"]) == "front_window_changed"
            return MacFourVerbsReply(
                ok: false,
                text: (windowChanged
                    ? "The \(appName) window I looked at isn't there to bring forward any more (front_window_changed). "
                    : "I couldn't bring that \(appName) window forward (\(raised?.error ?? "the switch was refused")). ")
                    + "I haven't acted. " + words,
                detail: extra.merging([
                    "error": .string(windowChanged ? "front_window_changed" : "front_raise_failed"),
                    "owner_front_changed": .bool(true),
                    "raise_diagnostic": raisedOutput["diagnostic"] ?? .null,
                ]) { _, new in new }
            )
        }
        let frame = anchored.flatMap { MacFourVerbs.frame(raisedOutput["window_frame"]) ?? $0.windowFrame }
        var reply = await run((targetPid, frame), nil)
        if Self.string(reply.detail["error"]) == "owner_changed_apps" {
            if windowless != nil { return reply }
            return stamped(reply, note: nil, [
                "brought_forward": .string(appName), "owner_front_changed": .bool(true), "owner_front_restored": .bool(false),
            ])
        }
        if targetPid == previous.pid {
            return stamped(reply, note: windowless == nil ? nil : "\(app) had no window, so I used its menu bar.",
                           ["owner_front_changed": reply.detail["owner_front_changed"] ?? .bool(false)])
        }
        if reply.ok, Self.menuOpen(pid: targetPid), context.foregroundRestoreHost != nil,
           let part = turn.macForeground, part.hold(lease, target: targetPid, context: context) {
            return stamped(reply, note: "Brought \(appName) forward for the act. The menu can stay open until the turn settles.", [
                "brought_forward": .string(appName), "owner_front_changed": .bool(true), "owner_front_restored": .bool(false),
            ])
        }
        let (words, extra) = await restore()
        reply = MacFourVerbsReply(ok: reply.ok, text: Self.frontDuringAct(reply.text), detail: reply.detail)
        let note = (windowless == nil ? "Brought \(appName) forward for the act. "
            : "\(app) had no window, so I brought it forward to use its menu bar. ") + words
        return stamped(reply, note: note, extra.merging([
            "brought_forward": .string(appName),
            "owner_front_changed": .bool(true),
        ]) { _, new in new })
    }

    func missBeforeRaise(verb rawVerb: String, target: String, in seen: Sighting, turn: Turn, context: MacOperationContext) async -> MacFourVerbsReply? {
        var verbName = Self.parseVerb(rawVerb).0
        if verbName == "press" { verbName = Self.pressMeansKey(target) ? "key" : "click" }
        guard let verb = MacActVerb(rawValue: verbName), !Self.isPotentialDynamicVisualReference(target),
              !target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let clickish = [MacActVerb.click, .open, .select, .toggle].contains(verb)
        if !(clickish && Self.isMenuPath(target)) {
            switch verb == .scroll ? Self.resolveScrollTarget(target, among: seen.targets, viewport: seen.visibleFrame ?? seen.windowFrame)
                : Self.resolve(target, among: seen.targets) {
            case .ambiguous: return nil
            case .hit(let candidate) where candidate.regionOnly || Self.answers(target, candidate): return nil
            default: break
            }
            if verb != .scroll {
                do { if case .hit? = try await mapResolve(target, in: seen) { return nil } }
                catch { return Self.appMapFailure(error) }
            }
            if verb != .scroll, Self.bareField(target, in: seen)?.hit != nil { return nil }
            if verb == .type, Self.typesAtFocus(target, in: seen) { return nil }
        }
        if clickish, Self.isMenuPath(target) { return nil }
        let name = seen.appName ?? "that app"
        let hint = await menuHint(target, verb: verb, app: seen.appName, turn: turn, context: context)
        return MacFourVerbsReply(
            ok: false,
            text: "Nothing in \(name)'s window is called \"\(target)\", so I didn't bring \(name) forward. Nothing moved."
                + hint.text + "\n" + seen.render,
            detail: hint.detail.merging([
                "error": .string("no_match"), "target": .string(target), "owner_front_changed": .bool(false)
            ]) { _, new in new }
        )
    }
}
