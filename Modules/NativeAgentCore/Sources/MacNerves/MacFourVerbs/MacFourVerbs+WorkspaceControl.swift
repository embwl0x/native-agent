import AppKit
import Synchronization
import NativeAgentCore
import SenseCore
import Foundation
import PersistenceCore
import NativeAgentShared

// Blueprint: | `MacFourVerbs+WorkspaceControl.swift` | `MacFourVerbs`: One verb vocabulary and exact frame/handle admission with canonical effects; a plain text after is judged inside the act on the window it was admitted for (a handle's own look's window), on the first window the act brings, held by identity and waited for until the after's deadline, when the app had none, unread if that window is gone or no longer selected, and a met one shows the view that matched; a sight verdict settles its operation record before any expectation judges the reply |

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
                             app: String? = nil, front: Bool = false, after: JSONValue? = nil, cleanup: JSONValue? = nil,
                             turn: Turn, context: MacOperationContext) async -> MacFourVerbsReply {
        if context.holdsActSerial {
            return await actSelectionHoldingSerial(verb: verb, handle: handle, frameID: frameID, text: text, mode: mode,
                direction: direction, scrollAmount: scrollAmount, app: app, front: front, after: after, cleanup: cleanup,
                turn: turn, context: context)
        }
        let sent = SentInput()
        let reply = await holdingActSerial(sent: sent, turn: turn, context: context) { context in
            let acted = await self.actSelectionHoldingSerial(verb: verb, handle: handle, frameID: frameID, text: text, mode: mode,
                direction: direction, scrollAmount: scrollAmount, app: app, front: front, after: after, cleanup: cleanup,
                turn: turn, context: context)
            self.dropStoppedBatch(after: acted)
            return acted
        }
        guard let reply else { return .init(ok: false, text: "The action was cancelled before it started.", detail: ["error": .string("cancelled")]) }
        return reply
    }

    private func actSelectionHoldingSerial(verb: String, handle: String, frameID: String, text: String?, mode: MacTypeMode,
                                           direction: String?, scrollAmount: Int?, app: String?, front: Bool, after: JSONValue?, cleanup: JSONValue?,
                                           turn: Turn, context: MacOperationContext) async -> MacFourVerbsReply {
        await MacActSerial.shared.ownInputs(context.driver)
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
        let frame = await MacLookFrameStore.shared.frame(frameId: frameID, context: context)
        if let app {
            guard let frame else {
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
        }
        if let text { body["text"] = .string(text) }
        body["mode"] = .string(mode.rawValue)
        if let direction { body["direction"] = .string(direction) }
        if let scrollAmount { body["scroll_amount"] = .int(Int64(scrollAmount)) }
        body["after"] = after
        body["cleanup"] = cleanup
        guard context.seat == nil, let frame, let pid = frame.pid else {
            return await judgedSelection(body, frame: frame, frameID: frameID, turn: turn, context: context)
        }
        var forward: [String: JSONValue] = [:]
        if front {
            let name = frame.appName ?? frame.bundleId ?? "that app"
            switch await broughtForward(name, body: ["pid": .int(Int64(pid)), "frame_id": .string(frameID)], turn: turn, context: context) {
            case .failure(let refusal): return refusal.reply
            case .success(let raised): forward = raised.receipt
            }
        }
        let request = body
        let reply = await seated(pid: pid, window: frame.windowIdentity, named: true, looking: verb == "scroll", turn: turn, context: context) { context in
            await judgedSelection(request, frame: frame, frameID: frameID, turn: turn, context: context)
        }
        return .init(ok: reply.ok, text: reply.text, detail: reply.detail.merging(forward) { _, new in new })
    }

    private func judgedSelection(_ body: [String: JSONValue], frame: MacLookFrame?, frameID: String,
                                 turn: Turn, context: MacOperationContext) async -> MacFourVerbsReply {
        guard context.actStepNumber == nil else {
            return await performSelection(body, frameID: frameID, turn: turn, context: context)
        }
        return await answering(pid: frame?.pid, spare: 0, context: context) { context in
            await self.selectionJudged(body, frame: frame, frameID: frameID, turn: turn, context: context)
        }
    }

    private func selectionJudged(_ body: [String: JSONValue], frame: MacLookFrame?, frameID: String,
                                 turn: Turn, context: MacOperationContext) async -> MacFourVerbsReply {
        if context.actAfter != nil {
            guard let frame, let pid = frame.pid else {
                return .init(ok: false, text: MacLookFrameStore.ResolveFailure.staleFrame.guidance,
                             detail: ["error": .string("stale_frame"), "effects": .string("none")])
            }
            let held = context.with(\.batchFrames, [frameID: frame])
            return await judgingAct(pid: pid, admitted: frame.windowIdentity, turn: turn, context: held) {
                await performSelection(body, frameID: frameID, turn: turn, context: held)
            }
        }
        let reply = await performSelection(body, frameID: frameID, turn: turn, context: context)
        return await settledBySight(reply, context: context)
    }

    private func performSelection(_ body: [String: JSONValue], frameID: String,
                                  turn: Turn, context: MacOperationContext) async -> MacFourVerbsReply {
        let baseline = context.actSight?.remove() ?? turn.macActSight?.remove()
        let before: Sighting?
        if let baseline, baseline.frameId == frameID,
           await baseline.isCurrent(app: nil, expectedPid: nil, turn: turn, context: context) {
            before = baseline
        } else { before = nil }
        let presses = ["click", "select", "toggle"].contains(Self.string(body["verb"]))
        let was = presses ? before?.pid.flatMap { MacWindowThing.read(pid: $0, context: context) } : nil
        let postRead = MacSightCaptureBinding(frameID: UUID().uuidString)
        do {
            let result = try await context.holding(\.capture, postRead) {
                context in try await host.dispatch(action: "act", body: body, turn: turn, context: context)
            }
            var detail = Self.operationDetail(result, app: postRead.walked?.read.app?.bundleIdentifier ?? postRead.walked?.read.app?.name)
            let output = Self.object(result.output)
            if case .object? = output["answer"] { detail["answer"] = output["answer"] }
            let note = Self.string(output["status_note"])
            let mismatch = output["status"] == .string("acted_mismatch")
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
                    verified: Self.hasMechanicalEvidence(output) || postRead.answerRead && postRead.maskedImage == nil,
                    turn: turn, context: context)
            }
            if case .seen(let after)? = observed {
                if result.ok { _ = Self.judgedBySight(&detail, saw: Self.saw(before: before, after: after)) }
                screen = after.render
            } else if let glance = output["glance"]?.nonblankString {
                var view = "raw view · accessibility · " + glance
                if let id = output["frame_id"]?.nonblankString {
                    if await MacLookFrameStore.shared.latestFrameId(context: context) == id {
                        view += " · frame_id: " + id
                    } else {
                        view += " · The glance's frame is no longer current."
                    }
                }
                screen = view
            } else {
                screen = output["how_to_read"]?.nonblankString.map { "raw view · accessibility · " + $0 }
            }
            let said: String
            if result.ok {
                said = (context.sentInput?.words ?? "The selected input was sent") + "." + (mismatch ? note.map { " " + $0 } ?? "" : "")
            } else {
                said = (output["performed"] == .bool(false) ? "The selected action did not run: " : "Whether the selected action worked is not known: ")
                    + (note ?? Self.string(output["detail"]) ?? Self.string(output["guidance"]) ?? result.error ?? MacActClosedLoop.unreadableEffect)
            }
            let reply = MacFourVerbsReply(ok: result.ok && !mismatch, text: said + (screen.map { "\n" + $0 } ?? ""), detail: detail)
            guard presses, let before, let handle = Self.string(body["handle"]) else { return reply }
            return await learned(reply, handle: handle, byPointer: false, before: before, was: was, context: context)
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
        private let firstSeen = Mutex<MacAXWindowIdentity?>(nil)
        var window: MacAXWindowIdentity? { firstSeen.withLock { $0 } }
        var last: MacSightCaptureBinding? {
            get { capture.withLock { $0 } }
            set {
                capture.withLock { $0 = newValue }
                firstSeen.withLock { $0 = $0 ?? newValue?.window }
            }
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
                  fields["target"] == nil || handle?.isEmpty == false else { return nil }
            switch fields["expect"] {
            case .string("answer")?:
                guard handle != nil, fields["value"] == nil else { return nil }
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

        func unavailable(_ capture: MacSightCaptureBinding, pid: Int32, context: MacOperationContext) -> String {
            let kind = digest == nil ? "changed answer" : "exact text"
            let label = target.flatMap { MacActClosedLoop.receiptText($0) } ?? (target == nil ? "focus" : "[redacted]")
            let check = "I can't check \(kind) at \(label)"
            guard capture.window?.pid == pid, let native = capture.window?.nativeWindow, let percept = capture.percept else {
                return check + " because I couldn't read the window."
            }
            let fresh = MacLookFrame.from(percept: percept, frameId: capture.frameID, capturedAt: Date(),
                windowTitle: percept.windowTitle, windowIdentity: capture.window, caps: MacPerceptionCompiler.comparisonCaps(for: percept))
            let reason: String
            if let frame, frame.windowIdentity?.nativeWindow != native || frame.windowIdentity?.holds(capture.window?.document) != true {
                reason = "different window or document"
            } else if let target {
                let old = frame?.readouts[target]?.path ?? frame?.entries[target]?.path
                let path = fresh.readouts[target]?.path ?? fresh.entries[target]?.path
                if frame == nil { reason = "no retained look" }
                else if old == nil || path == nil { reason = "missing handle" }
                else if path != old { reason = "control moved" }
                else if fresh.entries[target]?.ambiguous == true || percept.readouts.contains(where: { $0.handle == target && $0.handleAmbiguity != nil }) {
                    reason = "ambiguous control"
                } else if fresh.readouts[target]?.secret == true || fresh.entries[target]?.secret == true
                    || frame?.readouts[target]?.secret == true || frame?.entries[target]?.secret == true {
                    reason = "value withheld"
                } else if digest == nil && fresh.readouts[target] == nil { reason = "not a readout" }
                else { reason = "identity or value unreadable" }
            } else { reason = "focus moved or unreadable" }
            var choices: [String] = []
            let handles = Set(fresh.readouts.keys).union(digest == nil ? [] : Array(fresh.entries.keys))
            for key in handles.sorted() where choices.count < 3 {
                if fresh.readouts[key] == nil, let entry = fresh.entries[key], !MacActClosedLoop.canType(role: entry.role) { continue }
                var fields: [String: JSONValue] = ["expect": .string(digest == nil ? "answer" : "text"), "target": .string(key)]
                fields["value"] = digest.map(JSONValue.string)
                guard let candidate = ActAfter(fields, frame: fresh),
                      candidate.reading(capture, pid: pid, held: nil, context: context)?.shown == true,
                      let safe = MacActClosedLoop.receiptText(key) else { continue }
                choices.append(safe)
            }
            let options = choices.isEmpty ? "No readable match." : "Readable here: " + choices.joined(separator: ", ") + "."
            return "\(check) (\(reason)). \(options)"
        }

        func reading(_ capture: MacSightCaptureBinding, pid: Int32, held: MacAXNativeElementIdentity?,
                     context: MacOperationContext) -> (native: MacAXNativeElementIdentity, value: String, shown: Bool)? {
            guard capture.window?.pid == pid, let window = capture.window?.nativeWindow,
                  let percept = capture.percept, let nodes = capture.walked?.read.snapshot.nodes else { return nil }
            if let target, let frame {
                guard frame.windowIdentity?.nativeWindow == window, frame.windowIdentity?.holds(capture.window?.document) == true else { return nil }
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
                guard digest != nil, let entry = frame.entries[target], !entry.secret, !entry.ambiguous,
                      let current = MacLookFrame.entries(from: percept).values.first(where: {
                          if let held { return capture.nativeTargets[$0.path]?.identity == held }
                          return $0.handle == target && $0.path == entry.path
                      }), current.role == entry.role, !current.secret, !current.ambiguous else { return nil }
                return capture.editorValue(at: current.path, context: context)
            }
            guard (context.seat?.pid ?? MacKeyFront.app()?.pid) == pid,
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

    func judgingAct(pid: Int32?, admitted: MacAXWindowIdentity?, turn: Turn, context: MacOperationContext,
                    run: () async -> MacFourVerbsReply) async -> MacFourVerbsReply {
        guard let after = context.actAfter else { return await settledBySight(await run(), context: context) }
        defer { after.last = nil }
        guard let pid else {
            return .init(ok: false, text: "I couldn't identify the app for the declared result. Nothing was sent.",
                         detail: ["error": .string("front_unknown"), "effects": .string("none")])
        }
        let readContext = context.with(\.structuralOnlyActRead, true).with(\.actAfter, nil)
        var baseline: (native: MacAXNativeElementIdentity, value: String, shown: Bool)?
        if after.target != nil {
            let capture = MacSightCaptureBinding(frameID: UUID().uuidString)
            guard case .seen = await sight(part: nil, pid: pid, observed: capture, turn: turn, context: readContext), after.frame?.pid == pid,
                  let reading = after.reading(capture, pid: pid, held: nil, context: context) else {
                return .init(ok: false, text: after.unavailable(capture, pid: pid, context: context) + " Nothing was sent.",
                             detail: ["error": .string("after_target_unavailable"), "effects": .string("none")])
            }
            baseline = reading
        }
        var window: MacAXNativeElementIdentity?
        var isComing = false
        if after.onWindow != nil {
            if let admitted, admitted.pid == pid { window = admitted.nativeWindow }
            if window == nil {
                let capture = MacSightCaptureBinding(frameID: UUID().uuidString)
                switch await sight(part: nil, pid: pid, observed: capture, turn: turn, context: readContext) {
                case .seen: if capture.window?.pid == pid { window = capture.window?.nativeWindow }
                case .blind(let reply): isComing = Self.windowlessApp(reply.detail) && reply.detail["window_state"] == nil
                }
            }
            guard window != nil || isComing else {
                return .init(ok: false, text: "The window this act is for could not be established, so its after could not be checked there. Nothing was sent.",
                             detail: ["error": .string("after_target_unavailable"), "effects": .string("none")])
            }
        }
        let observer = after.onWindow == nil || isComing ? MacWaitSignals(effects: effectObserverSource, activation: appActivationSource, pid: pid) : nil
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
            return MacFourVerbsReply(ok: true, text: reply.text, detail: detail)
                .coming(ActCame(.unknown, "The repeat stopped early, so what was asked of it was not checked."))
        }
        if after.onWindow != nil {
            if isComing { window = after.window.flatMap { $0.pid == pid ? $0.nativeWindow : nil } }
            return await judgedOnWindow(reply, after: after, pid: pid, window: window, opening: observer, turn: turn, context: context)
        }
        let stop = ChatCancelFlag.stop(on: turn)
        func permitted() -> Bool {
            !Task.isCancelled && !context.expired && !ChatCancelFlag.isRaised(stop)
                && context.driver?.handedBack != true && context.driver?.yieldedToPerson != true
        }
        guard let signals = observer else { return reply }
        let location = after.target.map { "handle \($0)" } ?? "keyboard focus"
        var observed = after.last
        var latest: MacSightCaptureBinding?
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
        _ = await macSettle("act", signals: signals, patience: Double(after.waitMs) / 1000) {
            guard permitted() else { return true }
            let capture = observed ?? MacSightCaptureBinding(frameID: UUID().uuidString)
            latest = capture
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
        let note = text == nil && permitted() ? latest.map { after.unavailable($0, pid: pid, context: context) } ?? verdict.note : verdict.note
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
           reply.detail["verification"] != .string(MotorVerificationState.unverified.rawValue) || reply.detail["status"] == .string("acted") {
            detail["status_reason"] = verdict.reason.map(JSONValue.string)
            return MacFourVerbsReply(ok: true, text: reply.text, detail: detail).coming(ActCame(.unknown, note))
        }
        detail.merge(verdict.receipt) { _, new in new }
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
        let to: ActCame.To = verdict.status == "acted" ? .done : verdict.status == "acted_mismatch" ? .notDone : .unknown
        return MacFourVerbsReply(ok: to != .notDone, text: reply.text, detail: detail).coming(ActCame(to, note))
    }

    private func judgedOnWindow(_ reply: MacFourVerbsReply, after: ActAfter, pid: Int32,
                                window: MacAXNativeElementIdentity?, opening: MacWaitSignals?, turn: Turn, context: MacOperationContext) async -> MacFourVerbsReply {
        let held = await waited(until: after.onWindow, seconds: Double(after.waitMs) / 1000, pid: pid, window: window, holdsWindow: true,
                                typed: after.typed, opening: opening, turn: turn, context: context.with(\.actAfter, nil))
        let look = held.reply
        let first = look.text.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? look.text
        var detail = reply.detail
        detail["execution"] = .string("executed")
        switch look.detail["outcome"] {
        case .string("matched")?:
            supplementalSource?.clearActPicture()
            var said = reply.text
            if let matched = held.last {
                detail["frame_id"] = .string(matched.frameId)
                if let earlier = after.lastRender, let range = said.range(of: earlier, options: .backwards) {
                    said.replaceSubrange(range, with: matched.render)
                } else { said += "\n" + matched.render }
            }
            let sentence = first + (opening == nil ? "" : " The app had no window before.")
            if let save = Self.saveReceipts(detail).first, save["written"] != .bool(true) {
                return MacFourVerbsReply(ok: true, text: said, detail: detail)
                    .coming(ActCame(.unknown, sentence + " Save unconfirmed."))
            }
            detail.merge(MacActClosedLoop.ActClassification(status: "acted", readoutOnly: true).receipt) { _, new in new }
            for key in ["unverified_steps", "first_unverified_step", "next_call", "repeat_visibly_verified"] { detail[key] = nil }
            return MacFourVerbsReply(ok: true, text: said, detail: detail).coming(ActCame(.done, sentence))
        case .string("timeout")?:
            detail.merge(MacActClosedLoop.ActClassification(status: "acted_mismatch", reason: "after_predicate_mismatch").receipt) { _, new in new }
            detail["error"] = .string("after_predicate_mismatch")
            supplementalSource?.clearActPicture()
            return MacFourVerbsReply(ok: false, text: reply.text, detail: detail).coming(ActCame(.notDone, first))
        default:
            if held.last == nil { detail["frame_id"] = .null }
            return MacFourVerbsReply(ok: true, text: reply.text, detail: detail).coming(ActCame(.unknown, "The after was not checked: \(first)"))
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
