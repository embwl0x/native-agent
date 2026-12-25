import Foundation
import NativeAgentCore
import PersistenceCore
import AppKit
import SenseCore
import NativeAgentShared
import ApplicationServices
import DeskCore
import CoreGraphics
import UserNotifications
import os
import CoreText
import ScreenCaptureKit
// Blueprint: | `MacFourVerbs+SemanticHit.swift` | `MacFourVerbs`: `actOnHit`, `hitRefusal`, `hitRoute`, `dispatchHit`, `hitFailed`, `hitLanded` (one resolved candidate: admission, pointer/wheel/supplemental/popup routes, the closed-loop dispatch with one same-window second look, and the receipt naming what was actually acted on); a named click on a thing with no press goes by hand, and a named open is a double-click by hand; an accessibility action sent but answered with an error is judged by the effect it was sent for, as any other, and a change elsewhere is said beside it; a type into a web page's field goes by real keystrokes; a press is remembered as it settles |
extension MacFourVerbs {
    func actOnHit(_ once: ActOnce, sighting: Sighting, candidate: ActTarget, turn: Turn, context: MacOperationContext) async -> MacFourVerbsReply {
        if let reply = await hitRefusal(once, sighting: sighting, candidate: candidate, turn: turn, context: context) { return reply }
        let was = Self.remembers(once, candidate) ? sighting.pid.flatMap { MacWindowThing.read(pid: $0, context: context) } : nil
        if let reply = await hitRoute(once, sighting: sighting, candidate: candidate, version: was?.version, turn: turn, context: context) {
            return await pressLearned(reply, once, candidate, byPointer: true, before: sighting, was: was, context: context)
        }
        let dispatched: (result: MacControlResult, postRead: MacSightCaptureBinding, output: [String: JSONValue])
        switch await dispatchHit(once, sighting: sighting, candidate: candidate, turn: turn, context: context) {
        case .reply(let reply): return reply
        case .ready(let ready): dispatched = ready
        }
        guard dispatched.result.ok else {
            let reply = await hitFailed(once, sighting: sighting, candidate: candidate, result: dispatched.result, postRead: dispatched.postRead,
                output: dispatched.output, turn: turn, context: context)
            return await pressLearned(reply, once, candidate, byPointer: false, before: sighting, was: was, context: context)
        }
        let reply = await hitLanded(once, sighting: sighting, candidate: candidate, result: dispatched.result, postRead: dispatched.postRead,
            output: dispatched.output, turn: turn, context: context)
        return await pressLearned(reply, once, candidate, byPointer: false, before: sighting, was: was, context: context)
    }

    func hitRefusal(_ once: ActOnce, sighting: Sighting, candidate: ActTarget, turn: Turn, context: MacOperationContext) async -> MacFourVerbsReply? {
        if let first = once.firstSighted, candidate.label != first.label || candidate.kind != first.kind {
            return MacFourVerbsReply(ok: false,
                text: "The screen changed before I could act, and \"\(once.target)\" no longer names the \(first.kind) \"\(first.label)\" "
                    + "I first found. I haven't touched anything.\n" + sighting.render,
                detail: ["error": .string("subject_changed"), "target": .string(once.target), "effects": .string("none")])
        }
        if !candidate.regionOnly, !once.bareFieldHit, !(once.verb == .scroll && once.target.isEmpty), !Self.answers(once.target, candidate) {
            let hint = Self.elsewhere(once)
            return MacFourVerbsReply(
                ok: false,
                text: "Nothing here answers to \"\(once.target)\" exactly — the closest is \(Self.name(candidate)), "
                    + "which isn't it. I haven't touched anything." + hint.text + "\n" + sighting.render,
                detail: hint.detail.merging(["error": .string("no_match"), "target": .string(once.target),
                         "nearest": .array([.string(Self.recoveryName(candidate))])]) { _, new in new }
            )
        }
        if Self.committingVerbs.contains(once.verb), !candidate.regionOnly, !once.bareFieldHit,
           !Self.answers(once.target, candidate, exact: true) {
            return Self.inexact(once.target, candidate: candidate, in: sighting, elsewhere: Self.elsewhere(once).text)
        }
        if context.nativeSurfaceApp != nil, let label = context.nativeSurfaceLabel, candidate.label != label {
            return MacFourVerbsReply(ok: false,
                text: "The selected native surface changed before I could act. I haven't touched it; read the screen again.\n" + sighting.render,
                detail: ["error": .string("native_surface_changed")])
        }
        if once.verb != .scroll, candidate.enabled == nil, !Self.byHandOnly(once, candidate) {
            return MacFourVerbsReply(ok: false,
                text: "\(Self.name(candidate)) has no readable enabled state. Read the app again before acting.\n" + sighting.render,
                detail: ["error": .string("enabled_state_unavailable"), "target": .string(once.target), "effects": .string("none"),
                    "remedy": Self.inspectAppRemedy(sighting.appName, instruction: "Read this control's Accessibility state before acting.")])
        }
        if once.verb != .scroll, candidate.enabled == false {
            return MacFourVerbsReply(
                ok: false, text: "\(Self.name(candidate)) is disabled. Nothing was touched. Inspect this app for the prerequisite that enables it.\n"
                    + sighting.render,
                detail: ["error": .string("target_disabled"), "target": .string(once.target), "effects": .string("none"),
                    "remedy": Self.inspectAppRemedy(sighting.appName,
                        instruction: "Inspect this app for the prerequisite that enables the control; do not press it while disabled.")]
            )
        }
        if candidate.regionOnly, once.verb != .scroll, once.verb != .dismiss || candidate.handle.isEmpty {
            return MacFourVerbsReply(
                ok: false,
                text: """
                    \(Self.name(candidate)) is a region, not a control. I can scroll it; name a visible thing inside it to click, open, type, select, \
                    toggle, or dismiss.
                    """,
                detail: ["error": .string("region_needs_inner_target")]
            )
        }
        if candidate.physicalOnly,
           ![MacActVerb.click, .open, .scroll].contains(once.verb) {
            return MacFourVerbsReply(
                ok: false,
                text: """
                    \(Self.name(candidate)) is an unlabeled visual region, so I can physically click, open, scroll, move, hover, hold, or drag there \
                    without pretending I know its semantic role.
                    """,
                detail: ["error": .string("visual_region_needs_physical_action")]
            )
        }
        if once.mode == .append, candidate.isSupplemental {
            return MacFourVerbsReply(ok: false,
                text: "Append requires an accessibility text target whose contents and end position can be verified; nothing was typed.",
                detail: ["error": .string("append_target_unverifiable")])
        }
        return nil
    }

    static func byHandOnly(_ once: ActOnce, _ candidate: ActTarget) -> Bool {
        guard once.holding == nil, once.button == nil, !candidate.isSupplemental, candidate.frame != nil else { return false }
        switch once.verb {
        case .click: return !candidate.actions.contains("AXPress")
        case .open: return true
        default: return false
        }
    }

    func hitRoute(_ once: ActOnce, sighting: Sighting, candidate: ActTarget, version: String?, turn: Turn, context: MacOperationContext) async -> MacFourVerbsReply? {
        let physicalScroll = once.verb == .scroll
            && (once.target.isEmpty || once.amount > 0 || once.direction.isHorizontal || Self.physicalScrollKinds.contains(candidate.kind))
            && (once.amount > 0 || once.direction.isHorizontal || candidate.kind == "web area" || candidate.frame != nil)
        if physicalScroll {
            return await performSupplementalSemantic(
                once.verb,
                direction: once.direction,
                scrollAmount: once.amount,
                candidate: candidate,
                target: once.target,
                text: once.text,
                holding: once.holding,
                attention: once.attention,
                before: sighting
            , turn: turn, context: context)
        }
        var learnedPointer = false
        if once.verb == .click, once.holding == nil, once.button == nil, candidate.frame != nil {
            learnedPointer = await pressesByPointer(candidate, in: sighting, ways: once.ways, version: version)
        }
        let pressButton = learnedPointer || Self.byHandOnly(once, candidate) ? "left" : once.button
        if once.holding != nil || pressButton != nil {
            guard once.verb != .type else {
                return MacFourVerbsReply(
                    ok: false,
                    text: "I can't hold keys while typing text; use a key or chord action instead.",
                    detail: ["error": .string("holding_not_supported_for_type")]
                )
            }
            let reply = await performSupplementalSemantic(
                once.verb,
                direction: once.direction,
                scrollAmount: once.amount,
                candidate: candidate,
                target: once.target,
                text: once.text,
                holding: once.holding,
                button: pressButton,
                attention: once.attention,
                before: sighting,
                turn: turn, context: context)
            guard learnedPointer else { return reply }
            return MacFourVerbsReply(ok: reply.ok, text: reply.text, detail: reply.detail.merging(["route": .string("pointer")]) { _, new in new })
        }
        if candidate.isSupplemental {
            let reply = await performSupplementalSemantic(
                once.verb,
                direction: once.direction,
                scrollAmount: once.amount,
                candidate: candidate,
                target: once.target,
                text: once.text,
                holding: once.holding,
                attention: once.attention,
                before: sighting
            , turn: turn, context: context)
            guard once.reobservedAfterTransientMiss else { return reply }
            var detail = reply.detail
            detail["dynamic_reobserved"] = .bool(true)
            return MacFourVerbsReply(ok: reply.ok, text: reply.text, detail: detail)
        }
        if once.verb == .select, candidate.kind == "popup" {
            return await selectInPopup(candidate, option: once.text ?? once.target, before: sighting, attention: once.attention, turn: turn, context: context)
        }
        return nil
    }

    func dispatchHit(_ once: ActOnce, sighting: Sighting, candidate: ActTarget, turn: Turn, context: MacOperationContext) async
        -> ActOnceStep<(result: MacControlResult, postRead: MacSightCaptureBinding, output: [String: JSONValue])> {
        var body: [String: JSONValue] = [
            "verb": .string(once.verb.rawValue),
            "handle": .string(candidate.handle),
            "frame_id": .string(sighting.frameId),
        ]
        if let text = once.text { body["text"] = .string(text) }
        if once.verb == .dismiss, candidate.regionOnly { body["closes_surface"] = .bool(true) }
        if once.verb == .type { body["mode"] = .string(once.mode.rawValue) }
        if once.verb == .scroll { body["direction"] = .string(once.direction.rawValue) }
        if once.verb == .type, Self.keystrokeEditableKinds.contains(candidate.kind) {
            body["keystrokes"] = .bool(once.commitFollows || Self.searchLike(candidate) || Self.inWebPage(candidate, among: sighting.targets))
        }
        Self.addAttention(once.attention, to: &body)

        let result: MacControlResult
        let postRead = MacSightCaptureBinding(frameID: UUID().uuidString)
        do {
            result = try await context.holding(\.capture, postRead) { context in
                try await host.dispatch(action: "act", body: body, turn: turn, context: context)
            }
        } catch {
            return .reply(Self.unknownActionReply(error, operation: "\(once.verb.rawValue) \(Self.name(candidate))", app: sighting.appName))
        }
        let output = Self.object(result.output)
        if !result.ok, once.firstSighted == nil, output["performed"] == nil, Self.changedBeforeActing.contains(result.error ?? ""),
           !Self.outcomeUnknown(.init(ok: false, text: "", detail: Self.operationDetail(result))),
           Self.namesControl(once.target), let label = candidate.label, !label.isEmpty,
           let window = sighting.window, window.nativeWindow != nil {
            if window.closed(context: context) == true { return .reply(Self.sightedWindowClosed(once.target, screen: "")) }
            return .reply(await actOnce(verb: once.rawVerb, target: once.target, text: once.text, mode: once.mode, to: once.destination, toApp: once.destinationApp,
                seconds: once.seconds, holding: once.holding, button: once.rawButton, scrollAmount: once.scrollAmount, attention: once.attention, expect: once.expect, carry: once.carry, commitFollows: once.commitFollows, menus: once.menus, place: once.place,
                firstSighted: (label, candidate.kind, window), turn: turn, context: context))
        }
        return .ready((result, postRead, output))
    }

    func hitFailed(_ once: ActOnce, sighting: Sighting, candidate: ActTarget, result: MacControlResult, postRead: MacSightCaptureBinding,
                   output: [String: JSONValue], turn: Turn, context: MacOperationContext) async -> MacFourVerbsReply {
        let mechanism = Self.string(output["status_note"]) ?? Self.string(output["guidance"]) ?? Self.string(output["detail"]) ?? Self.string(
            output["message"]) ?? Self.refusalWords(result.error ?? "unknown", sent: Self.int(output["posted_events"]))
        let after = await sight(part: nil, pid: sighting.pid, observed: postRead, turn: turn,
            context: context.with(\.observingActResult, true))
        let erred = MacControl.accessibilityErredAfterSending(output)
        if erred || output["ax_delivered"] == .bool(true) || output["effects_may_have_occurred"] == .bool(true) {
            completedObservation(after, before: sighting, verified: Self.hasMechanicalEvidence(output), turn: turn, context: context)
        }
        if erred, once.verb != .type, case .seen(let hit) = after {
            let saw = Self.saw(before: sighting, after: hit)
            var detail = Self.operationDetail(result, app: sighting.appName)
            if [.changed, .elsewhere].contains(saw), Self.string(detail["status_reason"]).map(Self.beyondSight.contains) != true {
                detail.merge(["saw": .string(saw.rawValue), "status": .string("acted"), "verb": .string(once.verb.rawValue), "target": .string(once.target),
                              "matched": .string(Self.name(candidate)),
                              "verification": .string(MotorVerificationState.notRequired.rawValue)]) { _, new in new }
                for key in ["error", "verified", "status_note", "status_reason", "effects"] { detail[key] = nil }
                return MacFourVerbsReply(ok: true, text: "\(Self.pastTense(once.verb, direction: once.direction)) \(Self.name(candidate)).\n" + hit.render,
                                         detail: detail)
            }
        }
        var line = erred
            ? "\(Self.attempted(once.verb, direction: once.direction)) \(Self.name(candidate)). " + mechanism
            : (output["effects"] == .string("none") ? "Nothing was done" : "Not known to have worked")
                + ": \(once.verb.rawValue) \(Self.name(candidate)). " + mechanism
        var saw: Saw?
        if case .seen(let hit) = after {
            if erred { saw = Self.saw(before: sighting, after: hit) }
            line += "\n" + hit.render
        }
        var detail = Self.operationDetail(result, app: sighting.appName).merging([
            "error": .string(result.error ?? "refused"),
            "verb": .string(once.verb.rawValue),
            "target": .string(once.target),
        ]) { current, _ in current }
        if let saw { detail["saw"] = .string(saw.rawValue) }
        if result.error == "verb_not_supported_on_element", detail["remedy"] == nil {
            detail["remedy"] = Self.inspectAppRemedy(sighting.appName,
                instruction: "Inspect this app's controls and choose a supported action.")
        }
        return MacFourVerbsReply(ok: false, text: line, detail: detail)
    }

    func hitLanded(_ once: ActOnce, sighting: Sighting, candidate: ActTarget, result: MacControlResult, postRead: MacSightCaptureBinding,
                   output: [String: JSONValue], turn: Turn, context: MacOperationContext) async -> MacFourVerbsReply {
        let status = Self.string(output["status"]) ?? "acted_unobserved"
        let after = await sight(part: nil, pid: sighting.pid, observed: postRead, turn: turn,
            context: context.with(\.observingActResult, true))
        completedObservation(after, before: sighting, verified: Self.hasMechanicalEvidence(output) || postRead.answerRead && postRead.maskedImage == nil,
            turn: turn, context: context)
        let acted = Self.object(Self.object(Self.object(output["effect"])["acted_element"])["before"])
        let actedKind = Self.string(acted["role"]).map { MacScreenRender.kindName(role: $0) }
        let dismissPressed = Self.string(Self.object(output["dismiss_target"])["label"])
        func answersLabel(_ label: String) -> Bool {
            guard Self.exactName(label) == Self.exactName(candidate.label ?? "") else {
                return Self.exactName(label) == Self.exactName(once.target)
            }
            return Self.answers(once.target, candidate)
        }
        let matchedName: String = {
            if once.verb == .dismiss, let pressed = dismissPressed {
                return "\"\(pressed)\"" + (answersLabel(pressed) ? "" : " in the same dialog as \(Self.name(candidate))")
            }
            guard let actedKind else { return Self.name(candidate) }
            if Self.editableKinds.contains(actedKind) { return "the \(actedKind) in \(sighting.place)" }
            if let label = Self.string(acted["label"]), !label.isEmpty { return "\(actedKind) \"\(label)\"" }
            return "\(actedKind) \(Self.name(candidate))"
        }()
        let typedInto = once.verb == .type
            ? " into " + matchedName
            : nil
        let done = (typedInto == nil ? Self.pastTense(once.verb, direction: once.direction) : "Typed") + (typedInto ?? " " + matchedName) + "."
        var said = ["acted", "acted_changed"].contains(status) ? done
            : (typedInto == nil ? Self.attempted(once.verb, direction: once.direction) : "Tried to type") + (typedInto ?? " " + matchedName) + "."
        let numberNote = Self.bareNumberNote(once.target, chose: candidate, among: sighting.targets).map { " " + $0 } ?? ""
        var detail = Self.operationDetail(result)
        detail["verb"] = .string(once.verb.rawValue)
        detail["target"] = .string(once.target)
        detail["matched"] = .string(matchedName)
        detail["status"] = .string(status)
        detail["dynamic_reobserved"] = .bool(once.reobservedAfterTransientMiss)
        let wrongLabel: String? = {
            if once.verb == .dismiss {
                guard let pressed = dismissPressed, !answersLabel(pressed),
                      Self.object(output["dismiss_target"])["marked"] != .bool(true) else { return nil }
                return pressed
            }
            if Self.string(Self.object(Self.object(output["effect"])["acted_element"])["handle"]) == candidate.handle { return nil }
            guard let actedLabel = Self.string(acted["label"]), !answersLabel(actedLabel) else { return nil }
            return actedLabel
        }()
        if let actedLabel = wrongLabel {
            detail["status"] = .string("acted_on_different_target")
            detail["requested"] = .string(once.target)
            detail["matched"] = .string(actedLabel)
            detail["verification"] = .string(MotorVerificationState.failed.rawValue)
            detail.removeValue(forKey: "verification_evidence")
            var wrong = "\(Self.pastTense(once.verb, direction: once.direction)) \"\(actedLabel)\", not \"\(once.target)\" — "
                + "acted on a different target."
            if case .seen(let hit) = after { wrong += "\n" + hit.render }
            return MacFourVerbsReply(ok: false, text: wrong, detail: detail)
        }
        let seen: String
        switch after {
        case .seen(let hit):
            let saw = Self.saw(before: sighting, after: hit)
            if status != "acted_mismatch", Self.judgedBySight(&detail, saw: saw) || saw == .elsewhere { said = done }
            seen = "\n" + hit.render
        case .blind(let reply): seen = Self.blindWords(reply)
        }
        let isMismatch = status == "acted_mismatch"
        let note = isMismatch ? Self.string(output["status_note"]).map { " " + $0 } ?? "" : ""
        return MacFourVerbsReply(ok: !isMismatch, text: said + note + numberNote + seen, detail: detail)
    }
}
