import AppKit
import Synchronization
import NativeAgentCore
import SenseCore
import Foundation
import PersistenceCore
import NativeAgentShared

// Blueprint: | `MacFourVerbs+WorkspaceControl.swift` | `MacFourVerbs`: One verb vocabulary and exact frame/handle admission with canonical effects; a plain text after is judged inside the act on the window it was admitted for (a handle's own look's window), unread if that window is gone or no longer selected, and a met one shows the view that matched; a sight verdict settles its operation record before any expectation judges the reply |

extension MacFourVerbs {
    public static let selectionVerbs = MacActVerb.allCases.map(\.rawValue) + ["press"]
    public static let actionVerbs = Array(Set(selectionVerbs + PhysicalVerb.allCases.map(\.rawValue))).sorted()

    static func offeredVerbs(_ verbs: [String]) -> [String] {
        verbs.filter { actionVerbs.contains($0) }
    }

    public func actNativeSurface(verb: String, target: String, app: String,
                                 label: String? = nil, text: String? = nil, mode: MacTypeMode = .replace, turn: Turn,
                                     context: MacOperationContext) async -> MacFourVerbsReply {
        await context.holding(\.nativeSurfaceApp, app) { context in
            await context.holding(\.nativeSurfaceLabel, label) { context in
                await act(verb: verb, target: target, text: text, mode: mode, app: app, turn: turn, context: context)
            }
        }
    }

    public func actSelection(verb: String, handle: String, frameID: String,
                             text: String? = nil, mode: MacTypeMode = .replace, direction: String? = nil, scrollAmount: Int? = nil,
                             app: String? = nil, after: JSONValue? = nil, cleanup: JSONValue? = nil,
                             turn: Turn, context: MacOperationContext) async -> MacFourVerbsReply {
        if context.holdsActSerial {
            return await actSelectionHoldingSerial(verb: verb, handle: handle, frameID: frameID, text: text, mode: mode,
                direction: direction, scrollAmount: scrollAmount, app: app, after: after, cleanup: cleanup,
                dropsFlow: false, turn: turn, context: context)
        }
        let sent = SentInput()
        let reply = await holdingActSerial(sent: sent, context: context) { context in
            await self.actSelectionHoldingSerial(verb: verb, handle: handle, frameID: frameID, text: text, mode: mode,
                direction: direction, scrollAmount: scrollAmount, app: app, after: after, cleanup: cleanup,
                dropsFlow: true, turn: turn, context: context)
        }
        guard let reply else { return .init(ok: false, text: "The action was cancelled before it started.", detail: ["error": .string("cancelled")]) }
        return sent.describing(reply)
    }

    private func actSelectionHoldingSerial(verb: String, handle: String, frameID: String, text: String?, mode: MacTypeMode,
                                           direction: String?, scrollAmount: Int?, app: String?, after: JSONValue?, cleanup: JSONValue?,
                                           dropsFlow: Bool, turn: Turn, context: MacOperationContext) async -> MacFourVerbsReply {
        await MacActSerial.shared.ownInputs(context.driver)
        if dropsFlow, let root = flowRoot, let session = flowSession { Flow.dropped(root, scope: Self.actFlowScope(session)) }
        let verb = verb == "press" ? "click" : verb
        guard Self.selectionVerbs.contains(verb) else {
            return .init(ok: false, text: "A handle cannot use \"\(verb)\". Allowed verbs: "
                + Self.selectionVerbs.joined(separator: ", ") + ". Nothing was sent.",
                detail: ["error": .string("unsupported_selection_verb"), "verb": .string(verb),
                         "allowed_verbs": .array(Self.selectionVerbs.map(JSONValue.string))])
        }
        guard !handle.isEmpty, !frameID.isEmpty else {
            return .init(ok: false, text: "That selection is incomplete. Look again and select a current control.",
                         detail: ["error": .string("invalid_screen_selection")])
        }
        var body: [String: JSONValue] = ["verb": .string(verb), "handle": .string(handle), "frame_id": .string(frameID)]
        if let app {
            guard let frame = await MacLookFrameStore.shared.frame(frameId: frameID, context: context) else {
                let stale = MacLookFrameStore.ResolveFailure.staleFrame
                return .init(ok: false, text: stale.guidance + " Nothing was sent.", detail: ["error": .string(stale.rawValue)])
            }
            let named = [frame.appName, frame.bundleId].compactMap({ $0 }).contains { $0.caseInsensitiveCompare(app) == .orderedSame }
            let installed = named ? nil : (try? MacApplications.installedApplicationURL(named: app))?.standardizedFileURL
            guard named || (installed != nil
                && installed == frame.pid.flatMap({ NSRunningApplication(processIdentifier: $0) })?.bundleURL?.standardizedFileURL) else {
                return .init(ok: false, text: "That handle does not identify the requested app. Nothing was sent; read its screen again.",
                    detail: ["error": .string("selection_app_mismatch")])
            }
            body["background"] = .bool(frame.pid != MacKeyFront.app()?.processIdentifier)
        } else if let pid = await MacLookFrameStore.shared.frame(frameId: frameID, context: context)?.pid {
            body["background"] = .bool(pid != MacKeyFront.app()?.processIdentifier)
        }
        if let text { body["text"] = .string(text) }
        body["mode"] = .string(mode.rawValue)
        if let direction { body["direction"] = .string(direction) }
        if let scrollAmount { body["scroll_amount"] = .int(Int64(scrollAmount)) }
        body["after"] = after
        body["cleanup"] = cleanup
        if context.actStepNumber == nil, context.actAfter != nil {
            guard let frame = await MacLookFrameStore.shared.frame(frameId: frameID, context: context), let pid = frame.pid else {
                return .init(ok: false, text: MacLookFrameStore.ResolveFailure.staleFrame.guidance,
                             detail: ["error": .string("stale_frame"), "effects": .string("none")])
            }
            let held = context.with(\.batchFrames, [frameID: frame])
            return await judgingAct(pid: pid, admitted: frame, turn: turn, context: held) {
                await performSelection(body, frameID: frameID, app: app, turn: turn, context: held)
            }
        }
        let reply = await performSelection(body, frameID: frameID, app: app, turn: turn, context: context)
        guard context.actStepNumber == nil else { return reply }
        return await settledBySight(reply, context: context)
    }

    private func performSelection(_ body: [String: JSONValue], frameID: String, app: String?,
                                  turn: Turn, context: MacOperationContext) async -> MacFourVerbsReply {
        let baseline = context.actSight?.remove() ?? turn.macActSight?.remove()
        let before: Sighting?
        if let baseline, baseline.frameId == frameID,
           await baseline.isCurrent(app: app, expectedPid: context.requiredFrontPid, turn: turn, context: context) {
            before = baseline
        } else { before = nil }
        let postRead = MacSightCaptureBinding(frameID: UUID().uuidString)
        do {
            let result = try await context.holding(\.capture, postRead) {
                context in try await host.dispatch(action: "act", body: body, turn: turn, context: context)
            }
            var detail = Self.operationDetail(result, app: postRead.walked?.read.app?.bundleIdentifier ?? postRead.walked?.read.app?.name)
            let output = Self.object(result.output)
            if case .object? = output["answer"] { detail["answer"] = output["answer"] }
            let effect = Self.effectWords(output: output)
            let mismatch = effect.status == "acted_mismatch"
            let verified = result.ok && output["verified"] == .bool(true)
            if !result.ok { detail["error"] = .string(result.error ?? "selection_refused") }
            let screen: String?
            let observed: Sighted?
            if let acted = postRead.walked?.read.app {
                observed = await sight(part: nil, app: acted.bundleIdentifier ?? acted.name, pid: acted.processIdentifier,
                    observed: postRead, turn: turn, context: context.with(\.observingActResult, true))
            } else { observed = nil }
            if result.ok || output["ax_delivered"] == .bool(true) {
                completedObservation(observed, before: before,
                    verified: Self.hasMechanicalEvidence(output), turn: turn, context: context)
            }
            var judged: (acted: Bool, unread: String?) = (false, nil)
            var sawLine = ""
            if case .seen(let after)? = observed {
                let saw = Self.saw(before: before, after: after)
                if result.ok { judged = Self.judgedBySight(&detail, saw: saw) }
                sawLine = " " + Self.sawWords(saw, after: after)
                screen = after.render
            } else if let glance = output["glance"]?.nonblankString {
                var view = "raw view · accessibility · " + glance
                if let id = output["frame_id"]?.nonblankString {
                    if await MacLookFrameStore.shared.latestFrameId(context: context) == id {
                        view += " · frame_id: " + id
                    } else {
                        view += " · The glance's frame is no longer current. Use mac.look for current handles."
                    }
                }
                screen = view
            } else {
                screen = output["how_to_read"]?.nonblankString.map { "raw view · accessibility · " + $0 }
            }
            if result.error == "needs_front" {
                let refusal = Self.needsFront(Self.string(output["needs_front_reason"]) ?? "it needs real input to the window in front",
                    app: app ?? postRead.walked?.read.app?.name, screen: screen, delivered: Self.bool(output["ax_delivered"]) == true)
                return .init(ok: false, text: refusal.text, detail: detail.merging(refusal.detail) { _, new in new })
            }
            let said: String
            if judged.acted {
                said = (context.sentInput?.words ?? "The selected input was delivered") + "." + (judged.unread.map { " " + $0 } ?? "")
            } else if result.ok {
                said = (mismatch ? "The selected effect did not match. " : verified ? "Verified: " : "The selected input was delivered. ")
                    + effect.sentence
            } else {
                said = (output["performed"] == .bool(false) ? "The selected action did not run: " : "The selected action is unverified: ")
                    + (Self.string(output["status_note"]) ?? Self.string(output["detail"])
                        ?? Self.string(output["guidance"]) ?? result.error ?? effect.sentence)
            }
            return .init(ok: result.ok && !mismatch, text: said + sawLine + (screen.map { "\n" + $0 } ?? ""), detail: detail)
        } catch {
            return Self.unknownActionReply(error, operation: "the selected action",
                app: postRead.walked?.read.app?.bundleIdentifier ?? postRead.walked?.read.app?.name)
        }
    }
}

extension MacFourVerbs {
    package final class ActAfter: Sendable {
        package static let guidance = """
            Use after:{expect:"text",text:"<complete text>"} or after:{expect:"answer",target:"<readout handle>"}. \
            Choose the readout handle from the same structured look's detail.controls.readouts.
            """

        let digest: String?
        let target: String?
        let onWindow: String?
        let typed: [String]
        package let frame: MacLookFrame?
        let waitMs: Int
        private let capture = Mutex<MacSightCaptureBinding?>(nil)
        private let shown = Mutex<String?>(nil)
        var last: MacSightCaptureBinding? {
            get { capture.withLock { $0 } }
            set { capture.withLock { $0 = newValue } }
        }
        var lastRender: String? {
            get { shown.withLock { $0 } }
            set { shown.withLock { $0 = newValue } }
        }

        package init?(_ fields: [String: JSONValue], frame: MacLookFrame?) {
            let wait = fields["within_ms"]?.exactIntegerValue
            let handle = fields["target"]?.trimmedString
            guard fields.keys.allSatisfy({ ["expect", "value", "target", "within_ms"].contains($0) }),
                  fields["within_ms"] == nil || wait.map({ (0...MacActClosedLoop.maxWaitMs).contains($0) }) == true,
                  fields["target"] == nil || (handle?.isEmpty == false && frame != nil) else { return nil }
            switch fields["expect"] {
            case .string("answer")?:
                guard let handle, fields["value"] == nil, frame?.readouts[handle]?.handle == handle else { return nil }
                digest = nil
            case .string("text")?:
                guard case .string(let value)? = fields["value"], value.utf8.count == 64,
                      value.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
                digest = value
            default: return nil
            }
            target = handle
            onWindow = nil
            typed = []
            self.frame = frame
            waitMs = MacActClosedLoop.clampedWaitMs(wait)
        }

        package init(onWindow text: String, typed: [String]) {
            digest = nil
            target = nil
            onWindow = text
            self.typed = typed
            frame = nil
            waitMs = MacActClosedLoop.maxWaitMs
        }

        func reading(_ capture: MacSightCaptureBinding, pid: Int32, held: MacAXNativeElementIdentity?,
                     context: MacOperationContext) -> (native: MacAXNativeElementIdentity, value: String, shown: Bool)? {
            guard capture.window?.pid == pid, let window = capture.window?.nativeWindow,
                  let percept = capture.percept, let nodes = capture.walked?.read.snapshot.nodes else { return nil }
            if let target, let frame {
                guard frame.windowIdentity?.nativeWindow == window else { return nil }
                if let record = frame.readouts[target] {
                    guard !record.secret, record.handle == target,
                          let row = percept.readouts.first(where: {
                              if let held { return capture.nativeTargets[$0.path]?.identity == held }
                              return $0.handle == target && $0.path == record.path
                          }), row.role == record.role, row.handleAmbiguity == nil, !MacLookFrame.withheld(row.textJSON),
                          let native = capture.nativeTargets[row.path]?.identity, let node = nodes.first(where: { $0.path == row.path }) else { return nil }
                    if digest != nil {
                        guard row.source == "value", let value = node.attributes.value,
                              !node.attributes.labelUnreadable || MacControl.descriptionOnlyGap(node.attributes),
                              let text = MacControl.declaredText(value, at: node, in: nodes, native: native, context: context) else { return nil }
                        return (native, text.value, text.shown)
                    }
                    guard MacControl.textIsReadable(row.text, at: node, in: nodes) else { return nil }
                    return (native, row.text, true)
                }
                guard let entry = frame.entries[target], !entry.secret, !entry.ambiguous,
                      let current = MacLookFrame.entries(from: percept).values.first(where: {
                          if let held { return capture.nativeTargets[$0.path]?.identity == held }
                          return $0.handle == target && $0.path == entry.path
                      }), current.role == entry.role, !current.secret, !current.ambiguous else { return nil }
                return capture.editorValue(at: current.path, context: context)
            }
            guard MacKeyFront.app()?.processIdentifier == pid,
                  let focus = capture.observation?.inputFocus, focus.window == window,
                  let path = percept.focus?.path, let native = focus.element, held == nil || held == native,
                  capture.nativeTargets[path]?.identity == native, focus == MacAXWindowIdentity.Focus.read(pid: pid, context: context) else { return nil }
            if !MacLookFrame.withheld(percept.focus?.labelJSON), let editor = capture.editorValue(at: path, context: context) { return editor }
            guard digest != nil, let node = nodes.first(where: { $0.path == path }), MacActClosedLoop.canType(role: node.attributes.role),
                  !percept.affordances.contains(where: { $0.path == path && $0.secret }),
                  MacControl.descriptionOnlyGap(node.attributes), let value = node.attributes.value,
                  let text = MacControl.declaredText(value, at: node, in: nodes, native: native, context: context) else { return nil }
            return (native, text.value, text.shown)
        }
    }

    func judgingAct(pid: Int32?, admitted: MacLookFrame? = nil, turn: Turn, context: MacOperationContext,
                    run: () async -> MacFourVerbsReply) async -> MacFourVerbsReply {
        guard let after = context.actAfter else { return await settledBySight(await run(), context: context) }
        defer { after.last = nil }
        guard let pid else {
            return .init(ok: false, text: "I couldn't identify the app for the declared result. Nothing was sent.",
                         detail: ["error": .string("front_unknown"), "effects": .string("none")])
        }
        let readContext = context.with(\.structuralOnlyActRead, true).with(\.actAfter, nil)
        var baseline: (native: MacAXNativeElementIdentity, value: String, shown: Bool)?
        if let frame = after.frame {
            let capture = MacSightCaptureBinding(frameID: UUID().uuidString)
            guard frame.pid == pid, Date().timeIntervalSince(frame.capturedAt) <= MacLookFrameStore.ttlSeconds,
                  case .seen = await sight(part: nil, pid: pid, observed: capture, turn: turn, context: readContext),
                  let reading = after.reading(capture, pid: pid, held: nil, context: context) else {
                return .init(ok: false, text: "The declared target could not be confirmed as readable in this app. \(ActAfter.guidance) Nothing was sent.",
                             detail: ["error": .string("after_target_unavailable"), "effects": .string("none")])
            }
            baseline = reading
        }
        var window: MacAXNativeElementIdentity?
        if after.onWindow != nil {
            if let admitted {
                window = admitted.pid == pid ? admitted.windowIdentity?.nativeWindow : nil
            } else {
                let capture = MacSightCaptureBinding(frameID: UUID().uuidString)
                if case .seen = await sight(part: nil, pid: pid, observed: capture, turn: turn, context: readContext),
                   capture.window?.pid == pid { window = capture.window?.nativeWindow }
            }
            guard window != nil else {
                return .init(ok: false, text: "The window this act is for could not be established, so its after could not be checked there. Nothing was sent.",
                             detail: ["error": .string("after_target_unavailable"), "effects": .string("none")])
            }
        }
        let observer = after.onWindow == nil ? MacWaitSignals(effects: effectObserverSource, activation: appActivationSource, pid: pid) : nil
        defer { observer?.stop() }
        let reply = await settledBySight(await run(), context: context)
        guard reply.ok, reply.detail["status"] != .string("acted_mismatch"), reply.detail["error"] == nil else { return reply }
        if reply.detail["repeat_stopped_early"] == .bool(true) {
            var detail = reply.detail
            detail["status"] = .string("outcome_unknown")
            detail["execution"] = .string("executed")
            detail["verified"] = .bool(false)
            detail["verification"] = .string(MotorVerificationState.unverified.rawValue)
            detail["verification_evidence"] = nil
            return .init(ok: true, text: "The repeat stopped early. The declaration was not checked.\n" + reply.text, detail: detail)
        }
        if after.onWindow != nil, let window {
            return await judgedOnWindow(reply, after: after, pid: pid, window: window, turn: turn, context: context)
        }
        guard let signals = observer else { return reply }
        let location = after.target.map { "handle \($0)" } ?? "keyboard focus"
        var observed = after.last
        let held = baseline?.native ?? observed?.observation?.inputFocus?.element
        var text: (value: String, shown: Bool)?
        func classify(_ reading: (value: String, shown: Bool)?) -> MacActClosedLoop.ActClassification {
            if let digest = after.digest {
                return MacActClosedLoop.verify(.textDigest(digest, location: location), value: reading?.value,
                                               redactingText: reading?.shown == false)
            }
            guard let baseline, let handle = after.target else { return .init(status: "acted_unobserved") }
            return MacControl.MacActAnswer(handle: handle, native: baseline.native, before: baseline.value, after: reading?.value).verdict(held: false)
        }
        var verdict = classify(nil)
        let stop = ChatCancelFlag.stop(on: turn)
        func permitted() -> Bool {
            !Task.isCancelled && !context.expired && !ChatCancelFlag.isRaised(stop)
                && context.driver?.handedBack != true && context.driver?.yieldedToPerson != true
        }
        _ = await macSettle("act", signals: signals, patience: Double(after.waitMs) / 1000) {
            guard permitted() else { return true }
            let capture = observed ?? MacSightCaptureBinding(frameID: UUID().uuidString)
            if observed == nil {
                guard case .seen = await sight(part: nil, pid: pid, observed: capture, turn: turn,
                                               context: readContext.with(\.observingActResult, true)) else {
                    text = nil
                    return true
                }
            }
            observed = nil
            text = after.reading(capture, pid: pid, held: held, context: context).map { (value: $0.value, shown: $0.shown) }
            verdict = classify(text)
            return verdict.status == "acted"
        }
        if !permitted() { text = nil }
        if text == nil { verdict = classify(nil) }
        var detail = reply.detail
        if after.digest != nil {
            let published: String? = text.flatMap { $0.shown || verdict.status == "acted" ? $0.value : nil }
            detail["answer"] = .object(["value": published.flatMap { MacActClosedLoop.receiptText($0) }.map(JSONValue.string) ?? .null])
        } else if let baseline, let handle = after.target {
            let answer = MacControl.MacActAnswer(handle: handle, native: baseline.native, before: baseline.value, after: text?.value)
            detail["answer"] = answer.receipt
        } else { return reply }
        detail["execution"] = .string("executed")
        if verdict.reason.map(Self.unreadChecks.contains) == true, reply.detail["saw"] != nil,
           reply.detail["verification"] != .string(MotorVerificationState.unverified.rawValue) {
            detail["expectation"] = .string("unread")
            detail["status_reason"] = verdict.reason.map(JSONValue.string)
            return .init(ok: true, text: (verdict.note ?? "") + "\n" + reply.text, detail: detail)
        }
        detail.merge(verdict.receipt) { _, new in new }
        let expectation: String? = verdict.status == "acted" ? "met" : verdict.status == "acted_mismatch" ? "unmet"
            : verdict.reason.map(Self.unreadChecks.contains) == true ? "unread" : nil
        detail["expectation"] = expectation.map(JSONValue.string)
        if verdict.status != "acted_unobserved", detail["unverified_steps"] != nil { detail["message"] = nil }
        if verdict.status == "acted" {
            detail["unverified_steps"] = nil
            detail["first_unverified_step"] = nil
            detail["next_call"] = nil
            detail["repeat_visibly_verified"] = nil
        } else if verdict.status == "acted_mismatch" {
            detail["error"] = .string("after_predicate_mismatch")
        } else {
            detail["status"] = .string("outcome_unknown")
        }
        if verdict.status != "acted_unobserved" { supplementalSource?.clearActPicture() }
        var said = reply.text
        if verdict.status == "acted", reply.detail["verified"] != .bool(true),
           let sentence = said.range(of: " " + MacActClosedLoop.unreadableEffect) {
            said.removeSubrange(sentence)
        }
        return .init(ok: verdict.status != "acted_mismatch", text: (verdict.note ?? "") + "\n" + said, detail: detail)
    }

    private func judgedOnWindow(_ reply: MacFourVerbsReply, after: ActAfter, pid: Int32,
                                window: MacAXNativeElementIdentity, turn: Turn, context: MacOperationContext) async -> MacFourVerbsReply {
        let held = await waited(until: after.onWindow, seconds: Double(after.waitMs) / 1000, pid: pid, window: window, holdsWindow: true,
                                typed: after.typed, turn: turn, context: context.with(\.actAfter, nil))
        let look = held.reply
        let first = look.text.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? look.text
        var detail = reply.detail
        detail["execution"] = .string("executed")
        switch look.detail["outcome"] {
        case .string("matched")?:
            detail.merge(MacActClosedLoop.ActClassification(status: "acted").receipt) { _, new in new }
            detail["expectation"] = .string("met")
            if detail["unverified_steps"] != nil { detail["message"] = nil }
            for key in ["unverified_steps", "first_unverified_step", "next_call", "repeat_visibly_verified"] { detail[key] = nil }
            supplementalSource?.clearActPicture()
            var said = reply.text
            if let matched = held.last {
                detail["frame_id"] = .string(matched.frameId)
                if let earlier = after.lastRender, let range = said.range(of: earlier, options: .backwards) {
                    said.replaceSubrange(range, with: matched.render)
                } else { said += "\n" + matched.render }
            }
            let shown = Self.quoted(after.onWindow ?? "", typed: after.typed)
            let sentence = shown.prefix(1).uppercased() + String(shown.dropFirst()) + " is on the act's window."
            return .init(ok: true, text: sentence + "\n" + said, detail: detail)
        case .string("timeout")?:
            detail.merge(MacActClosedLoop.ActClassification(status: "acted_mismatch", reason: "after_predicate_mismatch").receipt) { _, new in new }
            detail["expectation"] = .string("unmet")
            detail["error"] = .string("after_predicate_mismatch")
            supplementalSource?.clearActPicture()
            return .init(ok: false, text: first + "\n" + reply.text, detail: detail)
        default:
            detail["expectation"] = .string("unread")
            if held.last == nil { detail["frame_id"] = .null }
            return .init(ok: true, text: "The after was not checked: \(first)\n" + reply.text, detail: detail)
        }
    }
}

extension MacSightCaptureBinding {
    func editorValue(at path: [Int], confirming insertion: String? = nil,
                     context: MacOperationContext) -> (native: MacAXNativeElementIdentity, value: String, shown: Bool)? {
        let field = percept?.affordances.first { $0.path == path }
        guard let nodes = walked?.read.snapshot.nodes, let node = nodes.first(where: { $0.path == path }),
              let native = nativeTargets[path]?.identity,
              let text = MacControl.editorText(node, in: nodes, native: native, field: field, confirming: insertion, context: context) else { return nil }
        return (native, text.value, text.shown)
    }
}
