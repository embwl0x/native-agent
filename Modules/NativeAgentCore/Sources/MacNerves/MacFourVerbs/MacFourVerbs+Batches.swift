import Foundation
import Synchronization
import NativeAgentCore
import PersistenceCore
import SenseCore
import NativeAgentShared
// Blueprint: | `MacFourVerbs+Batches.swift` | `MacFourVerbs`: Live ordered selections, complete step digests and stop settlement; a step may wait, briefly and within the act's time, until text is on the movement's one window and a wait step only waits; a wait not met, a window changed or a step left unconfirmed, kept ones included, stops the flow before the next step, and a step seen after its input is done and its own record settled, a failed settlement carried in the step's and the batch's result; a finished batch reports execution and effect apart, a stopped one counts what went out across its steps |

extension MacFourVerbs {

    static let maximumActSteps = 12
    static let unconfirmedStop = "step_unconfirmed"
    static let oneCallNudge = "A whole flow (menu, sheet, name, Save) fits in one act call with steps."

    final class SightCarry: Sendable {
        private let sighting = Mutex<Sighting?>(nil)
        var last: Sighting? {
            get { sighting.withLock { $0 } }
            set { sighting.withLock { $0 = newValue } }
        }
        func take(app: String?, expectedPid: Int32?, turn: Turn, context: MacOperationContext) async -> Sighting? {
            guard let seen = remove(), await seen.isCurrent(app: app, expectedPid: expectedPid, turn: turn, context: context) else { return nil }
            return seen
        }

        func remove() -> Sighting? {
            sighting.withLock { value in
                defer { value = nil }
                return value
            }
        }
    }

    final class SentInput: Sendable {
        private let recorded = Mutex<String?>(nil)
        private let admitted = Mutex<MacWindowSurface?>(nil)
        var words: String? { recorded.withLock { $0 } }
        var clickSurface: MacWindowSurface? {
            get { admitted.withLock { $0 } }
            set { admitted.withLock { $0 = newValue } }
        }

        func record(_ verb: String, at target: String, text: String? = nil, label: String? = nil,
                    secret: Bool = false, enclosing: MacScreenViewTextRedaction.EnclosingCaptionKinds = .none, holding: String? = nil) {
            let sent: String
            switch verb {
            case "key": sent = "Pressed \(MacActClosedLoop.receiptText(target) ?? "[redacted]")"
            case "interrupted": sent = "Sent an accessibility action to \(target) but lost track of keyboard focus"
            case "click": sent = "Clicked \(target)"
            case "right_click": sent = "Right-clicked \(target)"
            case "double_click": sent = "Double-clicked \(target)"
            case "triple_click": sent = "Triple-clicked \(target)"
            case "double_right_click": sent = "Double-right-clicked \(target)"
            case "type", "click_type":
                guard let text else { return }
                let shown: String
                if !secret, !MacScreenViewBuilder.isSecretField(role: "AXTextField", subrole: nil, label: label, value: text),
                   case .string(let safe) = MacScreenViewTextRedaction.redactedLegendString(text, valueChars: 80, under: label, enclosing: enclosing) {
                    shown = String(reflecting: safe)
                } else { shown = "[redacted]" }
                sent = verb == "click_type" ? "Clicked \(target) and sent \(shown)" : "Sent \(shown) to \(target)"
            default: return
            }
            let held = holding.flatMap { MacActClosedLoop.receiptText($0) }.map { " while holding \($0)" } ?? ""
            recorded.withLock { $0 = (sent + held).split(whereSeparator: \.isNewline).joined(separator: " ") }
        }

        func describing(_ reply: MacFourVerbsReply) -> MacFourVerbsReply {
            guard reply.ok, reply.detail["verification"] == .string("unverified"),
                  reply.detail["menu_path"] == nil, let words else { return reply }
            var detail = reply.detail
            let message = MacFourVerbs.unconfirmedInput(words, seen: reply.detail["observed_after"] == .bool(true))
            detail["message"] = .string(message)
            let rest = reply.text.hasPrefix(words + ". ") ? String(reply.text.dropFirst(words.count + 2)) : reply.text
            return .init(ok: true, text: message + "\n" + rest, detail: detail)
        }
    }

    private static func unconfirmedInput(_ sent: String, plural: Bool = false, seen: Bool) -> String {
        let outcome = plural ? "The effects are unconfirmed." : "The effect is unconfirmed."
        return "\(sent). \(outcome) " + (seen ? "What the window shows now is in this answer: check it before repeating the input."
            : "Use mac.look to check the window before repeating the input.")
    }

    func actSteps(_ steps: [MacActStep], app: String?, expect: FrontExpectation?, seen: Sighting? = nil,
                  flow: ActFlow? = nil, turn: Turn, context: MacOperationContext) async -> MacFourVerbsReply {
        guard steps.count <= Self.maximumActSteps else {
            return MacFourVerbsReply(
                ok: false,
                text: "That's \(steps.count) steps; one act takes at most \(Self.maximumActSteps). Nothing was touched.",
                detail: ["error": .string("too_many_steps")]
            )
        }
        let carry = SightCarry()
        carry.last = seen ?? turn.macActSight?.remove()
        var context = context.with(\.actSight, carry)
        let scope = flowSession.map(Self.actFlowScope)
        let keptLine = Self.keptLine(flow)
        let evidence = Experience.Ref(source: "act", id: turn.id)
        var outcomes: [String] = []
        var lines: [String] = []
        var unconfirmedLines: [Int: String] = [:]
        var screen: String?
        var looked = false
        func shown() -> String {
            lines.indices.map { at in unconfirmedLines[at].map { lines[at] + Self.unconfirmedInput($0, seen: looked) } ?? lines[at] }
                .joined(separator: "\n")
        }
        var frontChanged = false
        var unverified: [JSONValue] = []
        var unconfirmedMenus: [String] = []
        var unconfirmedInputs: [String] = []
        var emitted: Int64 = 0
        var axDelivered = false
        var wentOut = false
        var skipped = 0
        var sightOnly = false
        var recordErrors: [String] = []
        var lastSaw: JSONValue?
        var dragged: [JSONValue] = []
        let lastKept = flow.flatMap { flow in steps.indices.last(where: flow.kept) }
        let typed = steps.compactMap(\.text)
        func stop(at index: Int, _ reply: MacFourVerbsReply, why: String, mark: String?, completed: Int,
                  place: Bool, stepContext: MacOperationContext) async -> MacFourVerbsReply {
            var relooked: String?
            if Self.worldChangedRefusals.contains(why) || why == Self.unconfirmedStop && !looked, !Task.isCancelled, !context.expired {
                let now = await sight(part: nil, app: app, turn: turn,
                    context: stepContext.with(\.observingActResult, true).with(\.observationMode, .passive).with(\.actReadRetry, nil))
                if case .seen(let hit) = now {
                    screen = hit.render
                    relooked = hit.frameId
                    looked = true
                    completedObservation(now, before: nil, verified: false, imageTargeted: place, turn: turn, context: stepContext)
                } else {
                    screen = "The picture is from before the stop; a quiet look could not read the window now. Look again before acting."
                    looked = false
                }
            }
            var detail = reply.detail
            if let relooked { detail["frame_id"] = .string(relooked) }
            detail["failed_step"] = .int(Int64(index + 1))
            detail["steps_completed"] = .int(Int64(completed))
            if skipped > 0 { detail["steps_skipped"] = .int(Int64(skipped)) }
            detail["steps_total"] = .int(Int64(steps.count))
            detail["owner_front_changed"] = .bool(frontChanged)
            detail["requested_events_emitted"] = .int(emitted)
            if axDelivered { detail["ax_delivered"] = .bool(true) }
            if !unverified.isEmpty { detail["unverified_steps"] = .array(unverified) }
            if !recordErrors.isEmpty { detail["operation_record_error"] = .string(recordErrors.joined(separator: "; ")) }
            detail["dragged"] = dragged.isEmpty ? nil : .array(dragged)
            if wentOut {
                detail["effects_may_have_occurred"] = .bool(true)
                if detail["effects"] == .string("none") { detail["effects"] = .string("unknown") }
            }
            if let flow, let mark { outcomes.append(flow.mark(index, as: mark)) }
            let landed = outcomes + (flow?.landed.dropFirst(outcomes.count) ?? [])
            let stopped = MacFourVerbsReply(
                ok: false,
                text: "Stopped at step \(index + 1) of \(steps.count) (\(why))\(index + 1 < steps.count ? "; the rest were not run" : "").\n"
                    + shown() + (screen.map { "\n" + $0 } ?? ""),
                detail: detail
            )
            let cleanup: String?
            if let root = flowRoot, let scope, landed.contains(where: { !$0.hasPrefix("?") }) {
                do {
                    let count = landed.filter { !$0.hasPrefix("?") }.count
                    cleanup = try await Flow.stopped(root, scope: scope, landed: landed,
                        words: "mac.act stopped at step \(index + 1) (\(why)). Kept \(count) step outcomes.",
                        evidence: evidence, cause: [evidence.id])
                } catch { return Self.flowSettlementFailure(stopped, error) }
            } else { cleanup = nil }
            return Self.withFlowCleanup(MacFourVerbsReply(ok: false, text: keptLine + stopped.text, detail: stopped.detail), cleanup)
        }
        func waitFor(_ step: MacActStep, at index: Int, mark: String?, completed: Int) async -> MacFourVerbsReply? {
            let asked = step.within ?? Self.stepWaitSeconds
            let left = context.wallDate.map { $0.timeIntervalSinceNow - Self.stepWaitReserveSeconds } ?? asked
            let waitContext = context.with(\.observingActResult, true).with(\.actStepNumber, index + 1)
            let movement = carry.last
            let held = await waited(until: step.until, seconds: max(0, min(asked, Self.stepWaitLimitSeconds, left)), app: app,
                pid: movement?.pid ?? expect?.pid, window: movement?.window?.nativeWindow, holdsWindow: true, typed: typed,
                turn: turn, context: waitContext)
            completedObservation(held.last.map(Sighted.seen), before: nil, verified: true, turn: turn, context: waitContext)
            let said = held.reply.text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            if held.last == nil {
                context.actAfter?.last = nil
                screen = held.reply.detail["outcome"] == .string("elsewhere") ? nil
                    : "The window could not be read at the end of the wait. Look again before acting."
                looked = false
            } else if said.count > 1 {
                screen = String(said[1])
                looked = true
            }
            let timedOut = held.reply.detail["outcome"] == .string("timeout")
            let capped = timedOut && asked > Self.stepWaitLimitSeconds
                ? " A step waits at most \(Int(Self.stepWaitLimitSeconds)) seconds; for a longer wait, end the act there and call mac.wait, which holds no hand."
                : ""
            lines.append("\(index + 1) " + (step.waitsOnly ? "" : "then ") + (said.first.map(String.init) ?? "") + capped)
            guard !held.reply.ok else { return nil }
            let why = timedOut ? "until_not_seen" : Self.string(held.reply.detail["error"]) ?? "wait_failed"
            var detail = held.reply.detail
            if detail["error"] == nil { detail["error"] = .string(why) }
            if held.last == nil { detail["frame_id"] = .null }
            return await stop(at: index, .init(ok: false, text: held.reply.text, detail: detail), why: why, mark: mark, completed: completed,
                place: false, stepContext: waitContext)
        }
        for (index, asked) in steps.enumerated() {
            if let flow, flow.kept(index) {
                outcomes.append(flow.landed[index])
                if flow.landed[index].hasPrefix("~") {
                    let kept = "Kept step \(index + 1) from \(Self.clockTime(flow.at)) without repeating it"
                    unconfirmedLines[lines.count] = kept
                    lines.append("\(index + 1) ")
                    unconfirmedInputs.append(kept)
                    unverified.append(.int(Int64(index + 1)))
                } else {
                    lines.append("\(index + 1) \(asked.waitsOnly ? "wait" : asked.target) ✓ (landed \(Self.clockTime(flow.at)), not repeated)")
                }
                if flow.landed[index].hasPrefix("~"), index + 1 < steps.count {
                    return await stop(at: index, .init(ok: false, text: "", detail: ["error": .string(Self.unconfirmedStop)]),
                        why: Self.unconfirmedStop, mark: nil, completed: index + 1 - skipped, place: false, stepContext: context)
                }
                if index == lastKept, asked.until != nil,
                   let stopped = await waitFor(asked, at: index, mark: nil, completed: index + 1 - skipped) { return stopped }
                continue
            }
            if asked.waitsOnly {
                if let stopped = await waitFor(asked, at: index, mark: "?", completed: index - skipped) { return stopped }
                if let flow { outcomes.append(flow.mark(index, as: "")) }
                continue
            }
            let optional = asked.target.hasSuffix("?") && asked.target.count > 1
            let step = optional ? MacActStep(verb: asked.verb, target: String(asked.target.dropLast()), text: asked.text,
                                             mode: asked.mode, to: asked.to, place: asked.place,
                                             holding: asked.holding, button: asked.button,
                                             direction: asked.direction, scrollAmount: asked.scrollAmount,
                                             until: asked.until, within: asked.within) : asked
            let stepExpect: FrontExpectation? = index == 0 ? expect : expect.map { (pid: $0.pid, frame: nil) }
            let commitFollows = steps[(index + 1)...].first(where: { !$0.waitsOnly }).map(Self.pressesReturn) ?? false
            let previousTyped = index == 0 ? context.typedJustBefore
                : Self.parseVerb(steps[index - 1].verb).0 == "type" ? steps[index - 1].text : nil
            let typedBefore = ["key", "press"].contains(Self.parseVerb(step.verb).0) ? previousTyped : nil
            var stepContext = context
            stepContext.afterOwnStep = wentOut
            stepContext.actStepNumber = index + 1
            stepContext.sentInput = SentInput()
            context.actAfter?.last = nil
            let acted = await stepContext.holding(\.typedJustBefore, typedBefore) {
                context in guard !Task.isCancelled else {
                    return MacFourVerbsReply(ok: false, text: "The action was cancelled; no further steps ran.", detail: ["error": .string("cancelled")])
                }
                if let handle = step.handle, let frameID = step.frameID ?? context.batchFrames?[""]?.frameId {
                    if let expect, let frame = await MacLookFrameStore.shared.frame(frameId: frameID, context: context), frame.pid != expect.pid {
                        return MacFourVerbsReply(ok: false, text: "That handle belongs to another app; no input was sent.",
                            detail: ["error": .string("selection_app_mismatch")])
                    }
                    return await actSelection(verb: step.verb, handle: handle, frameID: frameID,
                        text: step.text, mode: step.mode, direction: step.direction, scrollAmount: step.scrollAmount,
                        app: app, turn: turn, context: context)
                }
                return await actOnce(
                    verb: step.direction.map { "scroll \($0)" } ?? step.verb,
                    target: step.target, text: step.text, mode: step.mode, to: step.to, toApp: nil,
                    seconds: nil, holding: step.holding, button: step.button, scrollAmount: step.scrollAmount, attention: nil,
                    app: app, expect: stepExpect, carry: carry, commitFollows: commitFollows, menus: !optional, place: step.place
                , turn: turn, context: context)
            }
            let reply = await settledBySight(acted, context: context)
            if case .object(var moved)? = reply.detail["dragged"] {
                moved["step"] = .int(Int64(index + 1))
                dragged.append(.object(moved))
            }
            if let failed = Self.string(reply.detail["operation_record_error"]) { recordErrors.append("step \(index + 1): \(failed)") }
            if optional, !Self.outcomeUnknown(reply), Self.string(reply.detail["error"]) == "no_match" {
                lines.append("\(index + 1) \(step.target) — not there, skipped (optional)")
                skipped += 1
                if let flow { outcomes.append(flow.mark(index, as: "?")) }
                continue
            }
            emitted += Self.int(reply.detail["requested_events_emitted"]) ?? Self.int(reply.detail["posted_events"]) ?? 0
            axDelivered = axDelivered || Self.bool(reply.detail["ax_delivered"]) == true
                || Self.string(reply.detail["ax_outcome"]) == "performed"
                || Self.array(reply.detail["ax_outcomes"]).contains { Self.string(Self.object($0)["ax_outcome"]) == "performed" }
            wentOut = wentOut || axDelivered || Self.inputLeftTheHand(reply) || Self.outcomeUnknown(reply)
            if wentOut { context.actReadRetry = nil }
            let parts = reply.text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            looked = parts.count > 1 && reply.detail["observed_after"] == .bool(true)
            if parts.count > 1 { screen = String(parts[1]) }
            else if step.handle != nil { screen = nil }
            if Self.bool(reply.detail["owner_front_changed"]) == true
                || Self.string(reply.detail["error"]) == "owner_changed_apps" { frontChanged = true }
            if reply.detail["saw"] != nil { lastSaw = reply.detail["saw"] }
            let verification = Self.string(reply.detail["verification"])
            let landed = verification == MotorVerificationState.satisfied.rawValue || verification == MotorVerificationState.notRequired.rawValue
            let mark = !reply.ok ? "✗" : (landed ? "✓" : context.actAfter == nil ? "~ (unverified)" : "(sent)")
            if reply.ok, !landed, reply.detail["menu_path"] == nil, let sent = stepContext.sentInput?.words {
                unconfirmedInputs.append("\(sent) (step \(index + 1))")
                if context.actAfter == nil { unconfirmedLines[lines.count] = sent }
                lines.append("\(index + 1) " + (context.actAfter == nil ? "" : sent + "."))
            } else {
                lines.append("\(index + 1) \(Self.stepLine(parts.first.map(String.init) ?? step.target, saw: reply.detail["saw"])) \(mark)")
            }
            if !reply.ok, Self.string(reply.detail["error"]) == "no_match" {
                lines[lines.count - 1] += " (if it only sometimes appears, write it as \"\(step.target)?\")"
            }
            guard reply.ok else {
                let why = Self.string(reply.detail["error"]) ?? Self.string(reply.detail["status"]) ?? "failed"
                return await stop(at: index, reply, why: why, mark: Self.outcomeUnknown(reply) ? "~" : "?", completed: index - skipped,
                    place: step.place != nil, stepContext: stepContext)
            }
            if verification == MotorVerificationState.notRequired.rawValue { sightOnly = true }
            if !landed {
                unverified.append(.int(Int64(index + 1)))
                if let path = Self.string(reply.detail["menu_path"]) {
                    unconfirmedMenus.append("\(path) (step \(index + 1))")
                }
                if index + 1 < steps.count {
                    var detail = reply.detail
                    detail["error"] = .string(Self.unconfirmedStop)
                    return await stop(at: index, .init(ok: false, text: reply.text, detail: detail), why: Self.unconfirmedStop, mark: "~",
                        completed: index + 1 - skipped, place: step.place != nil, stepContext: stepContext)
                }
            }
            if let flow { outcomes.append(flow.mark(index, as: landed ? "" : "~")) }
            if step.until != nil, let stopped = await waitFor(step, at: index, mark: nil, completed: index + 1 - skipped) { return stopped }
        }
        if screen == nil, case .seen(let hit) = await sight(part: nil, app: app, turn: turn,
            context: context.with(\.observingActResult, context.observingActResult || context.actAfter != nil)) { screen = hit.render; looked = true }
        let unsettled = context.actAfter != nil ? "" : Self.int(unverified.first).map { first in
            "; step \(first)'s effect" + (unverified.count > 1 ? " and \(unverified.count - 1) more are" : " is")
                + " unconfirmed. Establish the current state before another action"
        } ?? ""
        let absent = skipped == 0 ? "" : " (\(skipped) optional absent)"
        var outcome: [String: JSONValue] = unverified.isEmpty ? [:] : ["status": .string("outcome_unknown"), "execution": .string("executed")]
        var messages: [String] = []
        if !unconfirmedInputs.isEmpty {
            messages.append(Self.unconfirmedInput(unconfirmedInputs.joined(separator: ". "), plural: unconfirmedInputs.count > 1, seen: looked))
        }
        if !unconfirmedMenus.isEmpty { messages.append(Self.unconfirmedMenuPress(unconfirmedMenus.joined(separator: ", "))) }
        if !messages.isEmpty { outcome["message"] = .string(messages.joined(separator: " ")) }
        let summary = context.actAfter == nil && !unconfirmedInputs.isEmpty && unconfirmedInputs.count == steps.count && keptLine.isEmpty
            ? (steps.count == 1 ? "Ran one step." : "Ran all \(steps.count) steps.")
            : (keptLine.isEmpty ? (skipped == 0 ? "Did all \(steps.count) steps" : "Did \(steps.count - skipped) of \(steps.count) steps")
                : keptLine + "Did the rest") + absent + unsettled + "."
        let verification: MotorVerificationState = !unverified.isEmpty ? .unverified : sightOnly ? .notRequired : .satisfied
        var finishedDetail: [String: JSONValue] = [
            "steps_completed": .int(Int64(steps.count - skipped)),
            "steps_skipped": .int(Int64(skipped)),
            "steps_total": .int(Int64(steps.count)),
            "unverified_steps": .array(unverified),
            "first_unverified_step": unverified.first ?? .null,
            "operationState": .string(MacControlOperationState.completed.rawValue),
            "verification": .string(verification.rawValue),
            "owner_front_changed": .bool(frontChanged),
            "background": .bool(app != nil),
        ]
        finishedDetail["verified"] = verification == .notRequired ? nil : .bool(verification == .satisfied)
        finishedDetail["saw"] = lastSaw
        if !dragged.isEmpty { finishedDetail["dragged"] = .array(dragged) }
        if !recordErrors.isEmpty { finishedDetail["operation_record_error"] = .string(recordErrors.joined(separator: "; ")) }
        let finished = MacFourVerbsReply(
            ok: true,
            text: summary + "\n" + shown() + (screen.map { "\n" + $0 } ?? ""),
            detail: finishedDetail.merging(outcome) { $1 }
        )
        if let root = flowRoot, let scope {
            do {
                let cleanup = try await Flow.finished(root, scope: scope, evidence: evidence)
                return Self.withFlowCleanup(finished, cleanup)
            } catch {
                let steps = MacFourVerbsReply(ok: false, text: shown() + (screen.map { "\n" + $0 } ?? ""),
                                             detail: finished.detail.filter { !["operationState", "status", "execution"].contains($0.key) })
                return Self.flowSettlementFailure(steps, error)
            }
        }
        return finished
    }

    static func stepLine(_ said: String, saw: JSONValue?) -> String {
        guard saw != nil else { return said }
        let endings = [(" The window changed; it now shows:", " (the window changed)"),
                       (" Nothing in the window's reading changed.", " (nothing in the window changed)"),
                       (" The window now shows:", ""), (" It shows:", "")]
        for (ending, tag) in endings where said.hasSuffix(ending) { return String(said.dropLast(ending.count)) + tag }
        return said
    }

    private static func flowSettlementFailure(_ reply: MacFourVerbsReply, _ error: any Error) -> MacFourVerbsReply {
        var detail = reply.detail
        detail["flow_settlement_error"] = .string(error.localizedDescription)
        if detail["error"] == nil { detail["error"] = .string("flow_settlement_failed") }
        if detail["effects"] != .string("occurred"), detail["effects"] != .string("partial") { detail["effects"] = .string("unknown") }
        let words = "Saving the batch outcome failed: \(error.localizedDescription). Inspect the app to identify the remaining steps."
        return MacFourVerbsReply(ok: false, text: reply.text + "\n" + words, detail: detail)
    }

    private static func withFlowCleanup(_ reply: MacFourVerbsReply, _ cleanup: String?) -> MacFourVerbsReply {
        guard let cleanup else { return reply }
        var detail = reply.detail
        detail["flow_cleanup_error"] = .string(cleanup)
        let words = "The batch outcome was saved. Restoring SQLite fullfsync failed: \(cleanup)."
        return MacFourVerbsReply(ok: reply.ok, text: reply.text + "\n" + words, detail: detail)
    }

    static func actFlowScope(_ session: String) -> String { "mac.act/" + session }

    static func clockTime(_ stamp: String) -> String { String(stamp.dropFirst(11).prefix(8)) + "Z" }

    struct ActFlow: Sendable {
        var digests: [String]
        var landed: [String] = []
        var at = ""
        var implicitImageID: String?
        var implicitWindow: String?

        func mark(_ index: Int, as prefix: String) -> String {
            guard implicitImageID != nil || implicitWindow != nil else { return prefix + digests[index] }
            return prefix + digests[index] + "|" + (implicitImageID ?? "") + (implicitWindow.map { "|" + $0 } ?? "")
        }

        static func implicit(in landed: [String]) -> (image: String?, window: String?) {
            guard let bound = landed.first(where: { $0.contains("|") }) else { return (nil, nil) }
            let ids = bound.split(separator: "|", omittingEmptySubsequences: false).dropFirst().map { $0.isEmpty ? nil : String($0) }
            return (ids.first ?? nil, ids.dropFirst().first ?? nil)
        }

        static func windowKey(_ frame: MacLookFrame?) -> String? {
            guard let window = frame?.windowIdentity else { return nil }
            return SHA256Hex.of(utf8: [String(window.pid), window.role, window.subrole ?? "", window.title ?? "", window.document ?? ""]
                .joined(separator: "\u{1F}"))
        }

        func continues(_ landed: [String]) -> Bool {
            let did = Array(landed.reversed().drop { $0.hasPrefix("?") }.reversed())
            let prefix = did.map { entry in
                let digest = entry.prefix { $0 != "|" }
                return String(digest.hasPrefix("?") || digest.hasPrefix("~") ? digest.dropFirst() : digest)
            }
            return !prefix.isEmpty && digests.starts(with: prefix)
        }
        func kept(_ index: Int) -> Bool { landed.indices.contains(index) && !landed[index].hasPrefix("?") }
        var keptCount: Int { landed.filter { !$0.hasPrefix("?") }.count }
    }

    static func keptLine(_ flow: ActFlow?) -> String {
        guard let flow, flow.keptCount > 0 else { return "" }
        let unverified = flow.landed.filter { $0.hasPrefix("~") }.count
        return "Kept \(flow.keptCount) step\(flow.keptCount == 1 ? "" : "s") from \(clockTime(flow.at)) (\(unverified) unverified). Use again:true to run them all again. "
    }

    static func actStepDigests(_ steps: [MacActStep], app: String?) throws -> [String] {
        try steps.map { step in
            func point(_ point: MacPointerPosition?) -> JSONValue {
                point.map { .object(["x": .double($0.x), "y": .double($0.y)]) } ?? .null
            }
            var fields: [String: JSONValue] = [
                "app": app.map(JSONValue.string) ?? .null,
                "verb": .string(step.verb),
                "target": .string(step.target),
                "text": step.text.map(JSONValue.string) ?? .null,
                "mode": .string(step.mode.rawValue),
                "to": step.to.map(JSONValue.string) ?? .null,
                "place": step.place.map { .object([
                    "image": $0.image.map(JSONValue.string) ?? .null,
                    "at": point($0.at),
                    "to": point($0.to),
                ]) } ?? .null,
                "holding": step.holding.map(JSONValue.string) ?? .null,
                "button": step.button.map(JSONValue.string) ?? .null,
                "handle": step.handle.map(JSONValue.string) ?? .null,
                "frame_id": step.frameID.map(JSONValue.string) ?? .null,
            ]
            if MacFourVerbs.isScrollVerb(step.verb) {
                fields["direction"] = .string(step.direction ?? Self.parseVerb(step.verb).1.rawValue)
            }
            if let amount = step.scrollAmount, amount != 0 { fields["scroll_amount"] = .int(Int64(amount)) }
            if let until = step.until { fields["until"] = .string(until) }
            if let within = step.within { fields["within"] = .double(min(max(within, 0), Self.maxWaitSeconds)) }
            return try SHA256Hex.of(JSONValue.object(fields).serializedData(pretty: false))
        }
    }
}
