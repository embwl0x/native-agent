import AppKit
import ApplicationServices
import Foundation
import Synchronization
import NativeAgentCore
import PersistenceCore
import SenseCore
import NativeAgentShared
// Blueprint: | `MacFourVerbs+Batches.swift` | `MacFourVerbs`: Live ordered selections, complete step digests and stop settlement; a step may wait, briefly and within the act's time, until text is on the movement's one window and a wait step only waits; a wait not met, a window changed or a step left unconfirmed, kept ones included, stops the flow before the next step, and a step seen after its input is done and its own record settled, a failed settlement carried in the step's and the batch's result; the act's picture is of the moment the act ends, whatever ended it: the last step's own look, or one fresh look where something came after it; the look before a step aimed at an image takes one too, and an earlier picture never stands in for a later moment; a finished batch reports execution and effect apart, a stopped one counts what went out across its steps; a step says what the same act alone would (`came`), a stopped batch the verdict of the step it stopped at, and whether input went out stays apart from it, for what may be sent again; both name in words only the steps that did not land and say in `step_outcomes` what came of each step, in its own place |

extension MacFourVerbs {

    static let maximumActSteps = 12
    static let unconfirmedStop = "step_unconfirmed"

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
        var words: String? { recorded.withLock { $0 } }

        func record(_ verb: String, at target: String, text: String? = nil, label: String? = nil,
                    secret: Bool = false, caption: MacScreenViewTextRedaction.CaptionKinds = .none, holding: String? = nil) {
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
                   case .string(let safe) = MacScreenViewTextRedaction.redactedLegendString(text, valueChars: 80, under: label, caption: caption) {
                    shown = String(reflecting: safe)
                } else { shown = "[redacted]" }
                sent = verb == "click_type" ? "Clicked \(target) and sent \(shown)" : "Sent \(shown) to \(target)"
            default: return
            }
            let held = holding.flatMap { MacActClosedLoop.receiptText($0) }.map { " while holding \($0)" } ?? ""
            recorded.withLock { $0 = (sent + held).split(whereSeparator: \.isNewline).joined(separator: " ") }
        }
    }

    static func stepWords(_ reply: MacFourVerbsReply, sent: String?) -> String {
        let seen = reply.detail["saw"] == .string(Saw.unchanged.rawValue) ? "Nothing I could see changed." : MacActClosedLoop.unreadableEffect
        return (sent.map { $0 + "." } ?? reply.came.words ?? "") + " " + (string(reply.detail["status_note"]) ?? seen)
    }

    func actSteps(_ steps: [MacActStep], app: String?, expect: SeatExpectation?, seen: Sighting? = nil,
                  flow: ActFlow? = nil, turn: Turn, context: MacOperationContext) async -> MacFourVerbsReply {
        guard steps.count <= Self.maximumActSteps else {
            return MacFourVerbsReply(
                ok: false,
                text: "That's \(steps.count) steps; one act takes at most \(Self.maximumActSteps). Nothing was touched.",
                detail: ["error": .string("too_many_steps")]
            )
        }
        let carry = SightCarry()
        carry.last = seen ?? (context.actWindow == nil ? turn.macActSight?.remove() : nil)
        let context = context.with(\.actSight, carry)
        let scope = flowSession.map(Self.actFlowScope)
        var flow = flow
        let keptLine = Self.keptLine(flow)
        let evidence = Experience.Ref(source: "act", id: turn.id)
        var outcomes: [String] = []
        var stepOutcomes: [String] = []
        var lines: [String] = []
        var screen: String?
        var looked = false
        var unconfirmed: String?
        var lastNote: JSONValue?
        func shown(_ first: String) -> String {
            ([first, keptLine] + lines + [screen ?? ""]).filter { !$0.isEmpty }.joined(separator: "\n")
        }
        var unverified: [JSONValue] = []
        var emitted: Int64 = 0
        var axDelivered = false
        var wentOut = false
        var skipped = 0
        var sightOnly = false
        var recordErrors: [String] = []
        var lastSaw: JSONValue?
        var dragged: [JSONValue] = []
        var receipts: [JSONValue] = []
        var needsPicture = false
        var hasLastLook = false
        let lastKept = flow.flatMap { flow in steps.indices.last(where: flow.kept) }
        let typed = steps.compactMap(\.text)
        func owesPicture() -> Bool {
            needsPicture && !hasLastLook && supplementalSource != nil && !Task.isCancelled && !context.expired
                && context.driver?.allowsInput(context: context) != false
        }
        func stop(at index: Int, _ reply: MacFourVerbsReply, why: String, mark: String?, completed: Int,
                  place: Bool, stepContext: MacOperationContext) async -> MacFourVerbsReply {
            var relooked: String?
            let stepContext = stepContext.with(\.picturedLater, false)
            needsPicture = wentOut && !Self.hasMechanicalEvidence(reply.detail)
            if Self.worldChangedRefusals.contains(why) || why == Self.unconfirmedStop && !looked || owesPicture(),
               reply.detail["frame_id"] != .null, why != "cancelled", !Task.isCancelled, !context.expired {
                let now = await sight(part: nil, app: app, turn: turn,
                    context: stepContext.with(\.observingActResult, true).with(\.observationMode, .passive))
                if case .seen(let hit) = now {
                    screen = hit.render
                    relooked = hit.frameId
                    looked = true
                } else {
                    screen = "A quiet look could not read the window after the stop."
                    looked = false
                }
                completedObservation(now, before: nil, verified: false, imageTargeted: place, turn: turn, context: stepContext)
            }
            var detail = reply.detail
            if let relooked { detail["frame_id"] = .string(relooked) }
            detail["failed_step"] = .int(Int64(index + 1))
            detail["steps_completed"] = .int(Int64(completed))
            if skipped > 0 { detail["steps_skipped"] = .int(Int64(skipped)) }
            detail["steps_total"] = .int(Int64(steps.count))
            detail["step_outcomes"] = .array(stepOutcomes.map(JSONValue.string))
            detail["requested_events_emitted"] = .int(emitted)
            if axDelivered { detail["ax_delivered"] = .bool(true) }
            if !unverified.isEmpty { detail["unverified_steps"] = .array(unverified) }
            if !recordErrors.isEmpty { detail["operation_record_error"] = .string(recordErrors.joined(separator: "; ")) }
            detail["dragged"] = dragged.isEmpty ? nil : .array(dragged)
            detail["step_receipts"] = receipts.isEmpty ? nil : .array(receipts)
            if wentOut {
                detail["effects_may_have_occurred"] = .bool(true)
                if detail["effects"] == .string("none") { detail["effects"] = .string("unknown") }
            }
            if let flow, let mark { outcomes.append(flow.mark(index, as: mark)) }
            var landed = outcomes + (flow?.landed.dropFirst(outcomes.count) ?? [])
            if let bound = context.actWindow, bound.document == nil, let previous = flow?.implicitWindow,
               let current = ActFlow.windowKey(context), current != previous {
                let suffix = "|" + previous
                landed = landed.map { $0.hasSuffix(suffix) ? String($0.dropLast(previous.count)) + current : $0 }
            }
            let to = why == Self.unconfirmedStop ? .unknown : reply.came.to
            let said = why == Self.unconfirmedStop ? unconfirmed : reply.came.words
            let words = "Stopped at step \(index + 1) of \(steps.count)\(index + 1 < steps.count ? ", the rest were not run" : ""): " + (said ?? why)
            let stopped = MacFourVerbsReply(ok: false, text: shown(""), detail: detail).coming(ActCame(to, words))
            if let root = flowRoot, let scope, landed.contains(where: { !$0.hasPrefix("?") }) {
                do {
                    if flow?.landed.isEmpty == true { Flow.dropped(root, scope: scope) }
                    let count = landed.filter { !$0.hasPrefix("?") }.count
                    try await Flow.stopped(root, scope: scope, landed: landed,
                        words: "mac.act stopped at step \(index + 1) (\(why)). Kept \(count) step outcomes.",
                        evidence: evidence, cause: [evidence.id])
                } catch { return Self.flowSettlementFailure(stopped, error) }
            }
            return stopped
        }
        func waitFor(_ step: MacActStep, at index: Int, mark: String?, completed: Int) async -> MacFourVerbsReply? {
            let asked = step.within ?? Self.stepWaitSeconds
            let left = context.wallDate.map { $0.timeIntervalSinceNow - Self.stepWaitReserveSeconds } ?? asked
            let waitContext = context.with(\.observingActResult, true).with(\.actStepNumber, index + 1).with(\.picturedLater, true)
            let movement = carry.last
            let held = await waited(until: step.until, seconds: max(0, min(asked, Self.stepWaitLimitSeconds, left)), app: app,
                pid: movement?.pid ?? expect?.pid, window: context.actWindow?.nativeWindow ?? movement?.window?.nativeWindow, holdsWindow: true, typed: typed,
                turn: turn, context: waitContext)
            completedObservation(held.last.map(Sighted.seen), before: nil, verified: true, turn: turn, context: waitContext)
            hasLastLook = false
            screen = held.last?.render
            looked = held.last != nil
            if !looked { context.actAfter?.last = nil }
            guard !held.reply.ok else { return nil }
            let said = held.reply.text.prefix { !$0.isNewline }
            let timedOut = held.reply.detail["outcome"] == .string("timeout")
            let capped = timedOut && asked > Self.stepWaitLimitSeconds
                ? " A step waits at most \(Int(Self.stepWaitLimitSeconds)) seconds; for a longer wait, end the act there and call mac.wait, which holds no hand."
                : ""
            let why = timedOut ? "until_not_seen" : Self.string(held.reply.detail["error"]) ?? "wait_failed"
            var detail = held.reply.detail
            if detail["error"] == nil { detail["error"] = .string(why) }
            if held.last == nil { detail["frame_id"] = .null }
            return await stop(at: index, .init(ok: false, text: String(said) + capped, detail: detail), why: why, mark: mark, completed: completed,
                place: false, stepContext: waitContext)
        }
        for (index, asked) in steps.enumerated() {
            if let bound = context.actWindow {
                let frame = asked.handle == nil ? nil : context.batchFrames?[asked.frameID ?? ""]?.windowIdentity
                let same = frame.map { bound.holdsWindow($0) }
                    ?? (asked.handle == nil || flow?.kept(index) == true)
                if !same || bound.closed(context: context) == true || !bound.holdsDocument(context: context) {
                    let refusal = MacFourVerbsReply(ok: false, text: "I can't confirm this step belongs to the same window and document.",
                        detail: ["error": .string("sighted_window_changed"), "effects": .string("none")])
                    return await stop(at: index, refusal, why: "sighted_window_changed", mark: nil,
                        completed: index - skipped, place: false, stepContext: context)
                }
            }
            if context.actWindow == nil, index > 0, flow != nil {
                flow?.implicitWindow = ActFlow.windowKey(context)
            }
            if let flow, flow.kept(index) {
                outcomes.append(flow.landed[index])
                let keptOutcome = flow.landed[index].hasPrefix("~") ? "not_known" : "done"
                let waitsAgain = index == lastKept && asked.until != nil
                stepOutcomes.append(waitsAgain ? "not_known" : keptOutcome)
                if flow.landed[index].hasPrefix("~") {
                    unconfirmed = "It was sent at \(Self.clockTime(flow.at)) and not repeated. " + MacActClosedLoop.unreadableEffect
                    unverified.append(.int(Int64(index + 1)))
                }
                if flow.landed[index].hasPrefix("~"), index + 1 < steps.count {
                    return await stop(at: index, .init(ok: false, text: "", detail: ["error": .string(Self.unconfirmedStop)]),
                        why: Self.unconfirmedStop, mark: nil, completed: index + 1 - skipped, place: false, stepContext: context)
                }
                if waitsAgain {
                    if let stopped = await waitFor(asked, at: index, mark: nil, completed: index + 1 - skipped) { return stopped }
                    stepOutcomes[index] = keptOutcome
                }
                continue
            }
            if asked.waitsOnly {
                stepOutcomes.append("not_known")
                if let stopped = await waitFor(asked, at: index, mark: "?", completed: index - skipped) { return stopped }
                stepOutcomes[index] = "done"
                if let flow { outcomes.append(flow.mark(index, as: "")) }
                continue
            }
            let optional = asked.target.hasSuffix("?") && asked.target.count > 1
            let step = optional ? MacActStep(verb: asked.verb, target: String(asked.target.dropLast()), text: asked.text,
                                             mode: asked.mode, to: asked.to, place: asked.place,
                                             holding: asked.holding, button: asked.button,
                                             direction: asked.direction, scrollAmount: asked.scrollAmount,
                                             until: asked.until, within: asked.within) : asked
            let stepExpect: SeatExpectation? = index == 0 ? expect : expect.map { (pid: $0.pid, frame: nil) }
            let commitFollows = steps[(index + 1)...].first(where: { !$0.waitsOnly }).map(Self.pressesReturn) ?? false
            let previousTyped = index == 0 ? context.typedJustBefore
                : Self.parseVerb(steps[index - 1].verb).0 == "type" ? steps[index - 1].text : nil
            let typedBefore = ["key", "press"].contains(Self.parseVerb(step.verb).0) ? previousTyped : nil
            var stepContext = context
            stepContext.afterOwnStep = wentOut
            stepContext.actStepNumber = index + 1
            stepContext.sentInput = SentInput()
            let next = steps.indices.contains(index + 1) ? steps[index + 1] : nil
            stepContext.picturedLater = step.until != nil || next.map { $0.place == nil || $0.target.hasSuffix("?") } ?? false
            if step.place != nil, index > 0, !hasLastLook, supplementalSource != nil, !Task.isCancelled, !context.expired,
               case .seen(let now) = await sight(part: nil, app: app, turn: turn, context: stepContext.with(\.picturedLater, false)
                   .with(\.observingActResult, true).with(\.observationMode, .passive)) { carry.last = now }
            let lookBefore = carry.last?.frameId
            hasLastLook = false
            supplementalSource?.clearActPicture()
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
                        turn: turn, context: context)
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
            if let receipt = Self.stepReceipt(reply, at: index + 1) { receipts.append(receipt) }
            if let failed = Self.string(reply.detail["operation_record_error"]) { recordErrors.append("step \(index + 1): \(failed)") }
            if optional, !Self.outcomeUnknown(reply), Self.string(reply.detail["error"]) == "no_match" {
                lines.append("\(index + 1) \(step.target) — not there, skipped (optional)")
                skipped += 1
                stepOutcomes.append("skipped")
                if let flow { outcomes.append(flow.mark(index, as: "?")) }
                continue
            }
            let didAsBefore = reply.ok && context.movement?.asBefore == true && !Self.isUnproven(reply, asBefore: true)
            let to = didAsBefore ? .done : reply.came.to, landed = to == .done
            context.movement?.step(reply)
            emitted += Self.int(reply.detail["requested_events_emitted"]) ?? Self.int(reply.detail["posted_events"]) ?? 0
            let pressed = Self.bool(reply.detail["ax_delivered"]) == true
                || ([.object(reply.detail)] + Self.array(reply.detail["ax_outcomes"])).contains(where: MacAXActOutcome.wasSent)
            let sent = pressed || Self.inputLeftTheHand(reply) || Self.outcomeUnknown(reply)
            axDelivered = axDelivered || pressed
            wentOut = wentOut || sent
            if sent { needsPicture = !Self.hasMechanicalEvidence(reply.detail) }
            hasLastLook = !stepContext.picturedLater
                && (carry.last.map { $0.frameId != lookBefore } ?? (reply.detail["observed_after"] == .bool(false)))
            let parts = reply.text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            looked = parts.count > 1 && reply.detail["observed_after"] == .bool(true)
            if parts.count > 1 { screen = String(parts[1]) }
            else if step.handle != nil || reply.ok { screen = nil }
            if reply.detail["saw"] != nil { lastSaw = reply.detail["saw"] }
            lastNote = reply.detail["status_note"]
            stepOutcomes.append(to == .notDone ? "failed" : landed && step.until == nil ? "done" : "not_known")
            guard reply.ok, to != .notDone else {
                let why = Self.string(reply.detail["error"]) ?? Self.string(reply.detail["status"]) ?? "failed"
                let isAbsent = Self.string(reply.detail["error"]) == "no_match"
                let hint = isAbsent ? " If it only sometimes appears, write it as \"\(step.target)?\"." : ""
                let failed = MacFourVerbsReply(ok: false, text: (reply.came.words ?? why) + hint, detail: reply.detail)
                return await stop(at: index, failed, why: why, mark: Self.outcomeUnknown(failed) ? "~" : "?", completed: index - skipped,
                    place: step.place != nil, stepContext: stepContext)
            }
            if landed, reply.detail["verification"] != .string(MotorVerificationState.satisfied.rawValue) { sightOnly = true }
            if !landed {
                unverified.append(.int(Int64(index + 1)))
                unconfirmed = Self.stepWords(reply, sent: stepContext.sentInput?.words)
                if index + 1 < steps.count {
                    var detail = reply.detail
                    detail["error"] = .string(Self.unconfirmedStop)
                    return await stop(at: index, .init(ok: false, text: reply.text, detail: detail), why: Self.unconfirmedStop, mark: "~",
                        completed: index + 1 - skipped, place: step.place != nil, stepContext: stepContext)
                }
            }
            if let flow { outcomes.append(flow.mark(index, as: landed ? "" : "~")) }
            if step.until != nil {
                if let stopped = await waitFor(step, at: index, mark: nil, completed: index + 1 - skipped) { return stopped }
                if landed { stepOutcomes[index] = "done" }
            }
        }
        let picturesEnd = owesPicture()
        if screen == nil || picturesEnd {
            let ending = picturesEnd ? context.with(\.observingActResult, true).with(\.observationMode, .passive)
                : context.with(\.observingActResult, context.observingActResult || context.actAfter != nil)
            let now = await sight(part: nil, app: app, turn: turn, context: ending)
            if case .seen(let hit) = now { screen = hit.render }
            if picturesEnd {
                completedObservation(now, before: nil, verified: false, turn: turn, context: context.with(\.actStepNumber, steps.count))
            }
        }
        let did = steps.count - skipped
        let summary = !keptLine.isEmpty ? "Did the rest."
            : skipped == 0 ? (steps.count == 1 ? "Did the step." : "Did all \(steps.count) steps.") : "Did \(did) of \(steps.count) steps."
        let verification: MotorVerificationState = !unverified.isEmpty ? .unverified : sightOnly ? .notRequired : .satisfied
        var finishedDetail: [String: JSONValue] = [
            "steps_completed": .int(Int64(did)),
            "steps_skipped": .int(Int64(skipped)),
            "steps_total": .int(Int64(steps.count)),
            "step_outcomes": .array(stepOutcomes.map(JSONValue.string)),
            "unverified_steps": .array(unverified),
            "first_unverified_step": unverified.first ?? .null,
            "operationState": .string(MacControlOperationState.completed.rawValue),
            "verification": .string(verification.rawValue),
        ]
        finishedDetail["verified"] = verification == .notRequired ? nil : .bool(verification == .satisfied)
        finishedDetail["saw"] = lastSaw
        finishedDetail["status_note"] = lastNote
        if !unverified.isEmpty {
            finishedDetail["status"] = .string("outcome_unknown")
            finishedDetail["execution"] = .string("executed")
        }
        if !dragged.isEmpty { finishedDetail["dragged"] = .array(dragged) }
        if !receipts.isEmpty { finishedDetail["step_receipts"] = .array(receipts) }
        if !recordErrors.isEmpty { finishedDetail["operation_record_error"] = .string(recordErrors.joined(separator: "; ")) }
        var finished = MacFourVerbsReply(ok: true, text: shown(summary), detail: finishedDetail)
        if let unconfirmed { finished = finished.coming(ActCame(.unknown, "The last step: " + unconfirmed)) }
        if let root = flowRoot, let scope {
            if flow?.landed.isEmpty == true { Flow.dropped(root, scope: scope) }
            do {
                try await Flow.finished(root, scope: scope, evidence: evidence)
            } catch {
                let steps = MacFourVerbsReply(ok: false, text: finished.text,
                                             detail: finished.detail.filter { !["operationState", "status", "execution"].contains($0.key) })
                return Self.flowSettlementFailure(steps, error)
            }
        }
        return finished
    }

    static func stepReceipt(_ reply: MacFourVerbsReply, at step: Int) -> JSONValue? {
        let evidence = reply.detail.filter { ["saved_file", "ax_outcomes", "ax_outcome", "ax_native_code"].contains($0.key) && $0.value != .null }
        guard !evidence.isEmpty else { return nil }
        let verdict = reply.detail.filter { ["status", "status_reason", "verification"].contains($0.key) && $0.value != .null }
        return .object(evidence.merging(verdict) { $1 }.merging(["step": .int(Int64(step))]) { $1 })
    }

    private static func flowSettlementFailure(_ reply: MacFourVerbsReply, _ error: any Error) -> MacFourVerbsReply {
        var detail = reply.detail
        detail["flow_settlement_error"] = .string(error.localizedDescription)
        if detail["error"] == nil { detail["error"] = .string("flow_settlement_failed") }
        if detail["effects"] != .string("occurred"), detail["effects"] != .string("partial") { detail["effects"] = .string("unknown") }
        let words = "Saving the batch outcome failed: \(error.localizedDescription)."
        return MacFourVerbsReply(ok: false, text: reply.text, detail: detail)
            .coming(ActCame(.unknown, [reply.came.words, words].compactMap { $0 }.joined(separator: " ")))
    }

    func dropStoppedBatch(after reply: MacFourVerbsReply) {
        if Self.inputLeftTheHand(reply) || Self.outcomeUnknown(reply), let root = flowRoot, let session = flowSession {
            Flow.dropped(root, scope: Self.actFlowScope(session))
        }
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
            let window = ids.dropFirst().first ?? nil
            let same = window.flatMap { key in
                landed.allSatisfy { $0.hasPrefix("?") || $0.hasSuffix("|" + key) } ? key : nil
            }
            return (ids.first ?? nil, same)
        }

        static func windowKey(_ context: MacOperationContext) -> String? {
            guard let seat = context.seat, let window = seat.element, let number = MacSeat.number(window),
                  let launch = NSRunningApplication(processIdentifier: seat.pid)?.launchDate else { return nil }
            return MacAXExecutionLane.sync {
                do {
                    let document = try MacAXWindowIdentity.readDocument(window.element, context: context)
                    let raw = document == nil ? try MacAXAttributeRead.checkedText(window.element, kAXTitleAttribute, context: context) : nil
                    let title = MacWindowThing.documentTitle(raw)
                    guard document != nil || title != nil else { return nil }
                    if let bound = context.actWindow {
                        guard bound.nativeWindow == window, bound.holds(document, savedAs: seat.savedAs) else { return nil }
                    }
                    return SHA256Hex.of(utf8: [String(seat.pid), String(launch.timeIntervalSince1970), String(number),
                        document ?? "", title ?? ""].joined(separator: "\u{1F}"))
                } catch { return nil }
            }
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
        return "Kept \(flow.keptCount) step\(flow.keptCount == 1 ? "" : "s") from \(clockTime(flow.at)) (\(unverified) not known to have worked). Use again:true to run them all again. "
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
                "frame_id": .null,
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
