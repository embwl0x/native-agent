import Foundation
import Synchronization
import NativeAgentCore
import PersistenceCore
import SenseCore
import NativeAgentShared
// Blueprint: | `MacFourVerbs+Batches.swift` | `MacFourVerbs`: Live ordered selections, complete step digests and stop settlement; a finished batch reports execution and effect apart, a stopped one counts what went out across its steps |

extension MacFourVerbs {

    static let maximumActSteps = 12
    static let oneCallNudge = "A whole flow (menu, sheet, name, Save) fits in one act call with steps."

    final class SightCarry: Sendable {
        private let sighting = Mutex<Sighting?>(nil)
        var last: Sighting? {
            get { sighting.withLock { $0 } }
            set { sighting.withLock { $0 = newValue } }
        }
        func take() -> Sighting? {
            sighting.withLock { value in
                defer { value = nil }
                return value
            }
        }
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
        carry.last = seen
        let scope = flowSession.map(Self.actFlowScope)
        let keptLine = Self.keptLine(flow)
        let evidence = Experience.Ref(source: "act", id: turn.id)
        var outcomes: [String] = []
        var lines: [String] = []
        var screen: String?
        var frontChanged = false
        var unverified: [JSONValue] = []
        var emitted: Int64 = 0
        var axDelivered = false
        var wentOut = false
        var skipped = 0
        for (index, asked) in steps.enumerated() {
            if let flow, flow.kept(index) {
                lines.append("\(index + 1) \(asked.target) " + (flow.landed[index].hasPrefix("~")
                    ? "~ (its effect was unknown when the batch stopped at \(Self.clockTime(flow.at)); not repeated)"
                    : "✓ (landed \(Self.clockTime(flow.at)), not repeated)"))
                outcomes.append(flow.landed[index])
                if flow.landed[index].hasPrefix("~") { unverified.append(.int(Int64(index + 1))) }
                continue
            }
            let optional = asked.target.hasSuffix("?") && asked.target.count > 1
            let step = optional ? MacActStep(verb: asked.verb, target: String(asked.target.dropLast()), text: asked.text,
                                             mode: asked.mode, to: asked.to, place: asked.place,
                                             holding: asked.holding, button: asked.button,
                                             direction: asked.direction, scrollAmount: asked.scrollAmount) : asked
            let stepExpect: FrontExpectation? = index == 0 ? expect : expect.map { (pid: $0.pid, frame: nil) }
            let commitFollows = index + 1 < steps.count && Self.pressesReturn(steps[index + 1])
            let previousTyped = index == 0 ? context.typedJustBefore
                : Self.parseVerb(steps[index - 1].verb).0 == "type" ? steps[index - 1].text : nil
            let typedBefore = ["key", "press"].contains(Self.parseVerb(step.verb).0) ? previousTyped : nil
            var stepContext = context
            stepContext.afterOwnStep = index > 0
            let reply = await stepContext.holding(\.typedJustBefore, typedBefore) {
                context in guard !Task.isCancelled else {
                    return MacFourVerbsReply(ok: false, text: "The action was cancelled; no further steps ran.", detail: ["error": .string("cancelled")])
                }
                if let handle = step.handle, let frameID = step.frameID {
                    carry.last = nil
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
            if optional, Self.string(reply.detail["error"]) == "no_match" {
                lines.append("\(index + 1) \(step.target) — not there, skipped (optional)")
                skipped += 1
                if let flow { outcomes.append("?" + flow.digests[index]) }
                continue
            }
            emitted += Self.int(reply.detail["requested_events_emitted"]) ?? Self.int(reply.detail["posted_events"]) ?? 0
            axDelivered = axDelivered || Self.bool(reply.detail["ax_delivered"]) == true
                || Self.string(reply.detail["ax_outcome"]) == "performed"
                || Self.array(reply.detail["ax_outcomes"]).contains { Self.string(Self.object($0)["ax_outcome"]) == "performed" }
            wentOut = wentOut || axDelivered || Self.inputLeftTheHand(reply) || Self.outcomeUnknown(reply)
            let parts = reply.text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            if parts.count > 1 { screen = String(parts[1]) }
            else if step.handle != nil, step.frameID != nil { screen = nil }
            if Self.bool(reply.detail["owner_front_changed"]) == true
                || Self.string(reply.detail["error"]) == "owner_changed_apps" { frontChanged = true }
            let verified = Self.string(reply.detail["verification"]) == MotorVerificationState.satisfied.rawValue
            let mark = !reply.ok ? "✗" : (verified ? "✓" : "~ (unverified)")
            lines.append("\(index + 1) \(parts.first.map(String.init) ?? step.target) \(mark)")
            if !reply.ok, Self.string(reply.detail["error"]) == "no_match" {
                lines[lines.count - 1] += " (if it only sometimes appears, write it as \"\(step.target)?\")"
            }
            guard reply.ok else {
                let why = Self.string(reply.detail["error"]) ?? Self.string(reply.detail["status"]) ?? "failed"
                var detail = reply.detail
                detail["failed_step"] = .int(Int64(index + 1))
                detail["steps_completed"] = .int(Int64(index - skipped))
                if skipped > 0 { detail["steps_skipped"] = .int(Int64(skipped)) }
                detail["steps_total"] = .int(Int64(steps.count))
                detail["owner_front_changed"] = .bool(frontChanged)
                detail["requested_events_emitted"] = .int(emitted)
                if axDelivered { detail["ax_delivered"] = .bool(true) }
                if !unverified.isEmpty { detail["unverified_steps"] = .array(unverified) }
                if wentOut {
                    detail["effects_may_have_occurred"] = .bool(true)
                    if detail["effects"] == .string("none") { detail["effects"] = .string("unknown") }
                }
                if let flow { outcomes.append((Self.outcomeUnknown(reply) ? "~" : "?") + flow.digests[index]) }
                let landed = outcomes + (flow?.landed.dropFirst(outcomes.count) ?? [])
                let stopped = MacFourVerbsReply(
                    ok: false,
                    text: "Stopped at step \(index + 1) of \(steps.count) (\(why)); the rest were not run.\n"
                        + lines.joined(separator: "\n") + (screen.map { "\n" + $0 } ?? ""),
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
                let reply = MacFourVerbsReply(ok: false, text: keptLine + stopped.text, detail: stopped.detail)
                return Self.withFlowCleanup(reply, cleanup)
            }
            if let flow { outcomes.append((verified ? "" : "~") + flow.digests[index]) }
            if !verified { unverified.append(.int(Int64(index + 1))) }
        }
        if screen == nil, case .seen(let hit) = await sight(part: nil, app: app, turn: turn, context: context) { screen = hit.render }
        let unsettled = Self.int(unverified.first).map { first in
            "; step \(first)'s effect" + (unverified.count > 1 ? " and \(unverified.count - 1) more are" : " is")
                + " unconfirmed. Establish the current state before another action"
        } ?? ""
        let absent = skipped == 0 ? "" : " (\(skipped) optional absent)"
        let finished = MacFourVerbsReply(
            ok: true,
            text: (keptLine.isEmpty ? (skipped == 0 ? "Did all \(steps.count) steps" : "Did \(steps.count - skipped) of \(steps.count) steps")
                : keptLine + "Did the rest") + absent + unsettled + "."
                + "\n" + lines.joined(separator: "\n") + (screen.map { "\n" + $0 } ?? ""),
            detail: ([
                "steps_completed": .int(Int64(steps.count - skipped)),
                "steps_skipped": .int(Int64(skipped)),
                "steps_total": .int(Int64(steps.count)),
                "unverified_steps": .array(unverified),
                "first_unverified_step": unverified.first ?? .null,
                "operationState": .string(MacControlOperationState.completed.rawValue),
                "verification": .string((unverified.isEmpty ? MotorVerificationState.satisfied : .unverified).rawValue),
                "verified": .bool(unverified.isEmpty),
                "owner_front_changed": .bool(frontChanged),
                "background": .bool(app != nil),
            ] as [String: JSONValue]).merging(unverified.isEmpty ? [:] : ["status": .string("outcome_unknown"), "execution": .string("executed")]) { $1 }
        )
        if let root = flowRoot, let scope {
            do {
                let cleanup = try await Flow.finished(root, scope: scope, evidence: evidence)
                return Self.withFlowCleanup(finished, cleanup)
            } catch {
                let steps = MacFourVerbsReply(ok: false, text: lines.joined(separator: "\n") + (screen.map { "\n" + $0 } ?? ""),
                                             detail: finished.detail.filter { !["operationState", "status", "execution"].contains($0.key) })
                return Self.flowSettlementFailure(steps, error)
            }
        }
        return finished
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
        func continues(_ landed: [String]) -> Bool {
            let did = Array(landed.reversed().drop { $0.hasPrefix("?") }.reversed())
            return !did.isEmpty && digests.starts(with: did.map { $0.hasPrefix("?") || $0.hasPrefix("~") ? String($0.dropFirst()) : $0 })
        }
        func kept(_ index: Int) -> Bool { landed.indices.contains(index) && !landed[index].hasPrefix("?") }
        var keptCount: Int { landed.filter { !$0.hasPrefix("?") }.count }
    }

    static func keptLine(_ flow: ActFlow?) -> String {
        guard let flow, flow.keptCount > 0 else { return "" }
        let unverified = flow.landed.filter { $0.hasPrefix("~") }.count
        return "Kept \(flow.keptCount) steps from \(clockTime(flow.at)) (\(unverified) unverified). Use again:true to run them all again. "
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
            return try SHA256Hex.of(JSONValue.object(fields).serializedData(pretty: false))
        }
    }
}
