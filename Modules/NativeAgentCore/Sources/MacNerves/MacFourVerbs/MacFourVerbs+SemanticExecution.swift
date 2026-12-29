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
// Blueprint: | `MacFourVerbs+SemanticExecution.swift` | A proven image press takes the named press’s effect check and settlement. Shared semantic/physical execution; only a press verb presses a marked control, and focus never does; a marked control that drifted or could not be read is looked at fresh once before the act is refused, and a refusal says why |
extension MacFourVerbs {
    static let pressVerbs: Set<MacActVerb> = [.click, .select, .toggle, .dismiss]
    static let keystrokeEditableKinds: Set<String> = ["text", "text area", "combo", "searchfield", "search field"]

    static func searchLike(_ candidate: ActTarget) -> Bool {
        [candidate.kind, candidate.label ?? "", candidate.placeholder ?? ""].contains { words in
            normalize(words).split(separator: " ").contains { $0.hasPrefix("search") }
        }
    }
    static func inWebPage(_ candidate: ActTarget, among targets: [ActTarget]) -> Bool {
        guard let path = candidate.sourceAXPath else { return false }
        return targets.contains { area in
            area.kind == "web area" && area.sourceAXPath.map { path.count > $0.count && path.starts(with: $0) } == true
        }
    }
    static func pressesReturn(_ step: MacActStep) -> Bool {
        let verb = parseVerb(step.verb).0
        let target = step.target.hasSuffix("?") && step.target.count > 1 ? String(step.target.dropLast()) : step.target
        guard verb == "key" || (verb == "press" && pressMeansKey(target)),
              let chords = try? MacKeySyntax.parseChords(keySpec(target) ?? target), chords.count == 1,
              let chord = chords.first else { return false }
        return chord.modifiers.isEmpty && chord.keyCode == MacKeySyntax.namedKeys["return"]
    }

    static func personActiveRefusal() -> MacFourVerbsReply? {
        guard let ago = MacPersonInput.activeSecondsAgo() else { return nil }
        return MacFourVerbsReply(
            ok: false,
            text: """
                The user is using the Mac (input \(Int(ago.rounded()))s ago), so nothing was typed. Let them finish and hand back control before \
                continuing.
                """,
            detail: ["error": .string("person_active"), "person_active": .bool(true), "effects": .string("unknown"),
                "remedy": Repair.why(owner: "Mac foreground control", tap: "NativeAgent Mac chat > composer controls > Let [agent name] use the Mac",
                    instruction: """
                        Let the user finish. Under Full Mac, the next action reacquires control; otherwise ask them to use Let [agent name] use \
                        the Mac.
                        """)]
        )
    }
    internal func typeKeystrokes(
        _ text: String, into place: String, before: Sighting?,
        attention: BurstAttention?,
        turn: Turn, context: MacOperationContext
    ) async -> MacFourVerbsReply {
        if context.seat?.inFront != false, let busy = Self.personActiveRefusal() { return busy }
        let reply = await performHand(
            body: ["gesture": .string("type"), "text": .string(text)],
            description: "Typed into \(place) with the keyboard.",
            attention: attention,
            before: before,
            turn: turn, context: context)
        var detail = reply.detail
        detail["verb"] = .string("type")
        return MacFourVerbsReply(ok: reply.ok, text: reply.text, detail: detail)
    }
    func performSupplementalSemantic(
        _ verb: MacActVerb,
        direction: ScrollDirection,
        scrollAmount: Int = 0,
        candidate: ActTarget,
        target: String,
        text: String?,
        holding: String?,
        button: String? = nil,
        attention: BurstAttention?,
        before: Sighting,
        turn: Turn, context: MacOperationContext
    ) async -> MacFourVerbsReply {
        let spokenTarget = Self.spokenName(candidate, requestedAs: target)
        let pressed = verb == .click && button != "right" && !candidate.isSupplemental && !candidate.physicalOnly
            ? candidate : nil
        if let viewId = candidate.viewId, let mark = candidate.mark,
           verb == .type || Self.pressVerbs.contains(verb), holding == nil, button == nil {
            var body: [String: JSONValue] = [
                "view": .string(viewId),
                "mark": .int(Int64(mark)),
            ]
            if verb == .type {
                guard let text, !text.isEmpty else {
                    return MacFourVerbsReply(ok: false, text: "Nothing to type into \(spokenTarget).")
                }
                body["value"] = .string(text)
            } else {
                body["action"] = .string("AXPress")
            }
            let first = await performObservedDispatch(
                action: "ax_act",
                body: body,
                description: Self.pastTense(verb, direction: direction) + " " + spokenTarget + ".",
                before: before,
                target: target,
                verb: verb.rawValue,
                attention: attention
            , turn: turn, context: context)
            guard !first.ok, !Self.outcomeUnknown(first),
                  ["mark_drifted", "ax_evidence_unavailable"].contains(where: { Self.string(first.detail["error"])?.hasPrefix($0) == true }),
                  let window = before.window, window.nativeWindow != nil, window.closed(context: context) != true,
                  let pid = before.pid,
                  case .seen(let fresh) = await sight(part: nil, turn: turn, context: context),
                  fresh.pid == pid,
                  Self.outsideSightedWindow(window, fresh, target: target, context: context) == nil,
                  case .hit(let again) = Self.resolve(target, among: fresh.targets),
                  Self.answers(target, again, exact: Self.committingVerbs.contains(verb)),
                  let freshView = again.viewId, let freshMark = again.mark else { return first }
            body["view"] = .string(freshView)
            body["mark"] = .int(Int64(freshMark))
            return await performObservedDispatch(
                action: "ax_act",
                body: body,
                description: Self.pastTense(verb, direction: direction) + " " + Self.spokenName(again, requestedAs: target) + ".",
                before: fresh,
                target: target,
                verb: verb.rawValue,
                attention: attention
            , turn: turn, context: context)
        }
        var body: [String: JSONValue] = [:]
        var flick = 6
        guard let candidateFrame = Self.visiblePortion(of: candidate.frame, within: before.visibleFrame) else {
            return MacFourVerbsReply(
                ok: false,
                text: "I can see \(spokenTarget), but I do not have a safe point for it.",
                detail: ["error": .string("target_has_no_physical_point")]
            )
        }
        guard let point = Self.safeAimPoint(for: candidate, in: candidateFrame,
            describedBy: target) else {
            return Self.obstructedPointReply(screen: before.render)
        }
        body["x"] = .double(point.x)
        body["y"] = .double(point.y)
        if candidate.kind == "web area", !direction.isHorizontal {
            flick = max(flick, Int(Double(MacDocumentRead.scrollStepPoints(viewportHeight: candidateFrame.h)) / CGEventSink.pageLine))
        }
        if let holding { body["holding"] = .string(holding) }
        if let button { body["button"] = .string(button) }
        switch verb {
        case .doubleClick: body["gesture"] = .string("double_click")
        case .rightClick:
            body["gesture"] = .string("click")
            body["button"] = .string("right")
        case .hover: body["gesture"] = .string("hover")
        case .focus:
            return MacFourVerbsReply(ok: false,
                text: "\(spokenTarget) takes no keyboard focus through Accessibility, and pressing it could set it off, so nothing was sent.",
                detail: ["error": .string("focus_requires_accessibility"), "effects": .string("none")])
        case .goToFolder:
            return MacFourVerbsReply(ok: false,
                text: "\(spokenTarget) can't be read through Accessibility, so I can't tell which panel it is in. Nothing was sent.",
                detail: ["error": .string("file_panel_unavailable"), "effects": .string("none")])
        case .click, .select, .toggle, .dismiss:
            body["gesture"] = .string("click")
        case .open:
            body["gesture"] = .string("double_click")
        case .type:
            guard let text, !text.isEmpty else {
                return MacFourVerbsReply(ok: false, text: "Nothing to type into \(spokenTarget).")
            }
            body["gesture"] = .string("click_type")
            body["text"] = .string(text)
        case .scroll:
            body["gesture"] = .string("scroll")
            let magnitude = Int64(scrollAmount == 0 ? flick : scrollAmount)
            body["dx"] = .int(direction == .left ? magnitude : direction == .right ? -magnitude : 0)
            body["dy"] = .int(direction == .up ? magnitude : direction == .down ? -magnitude : 0)
        }
        if context.nativeSurfaceApp != nil, before.pid == nil {
            return MacFourVerbsReply(ok: false,
                text: "The selected native surface changed before I could act. I haven't touched it; read the screen again.\n" + before.render,
                detail: ["error": .string("native_surface_changed")])
        }
        let path = PointerPath(source: PointerAim(before, candidate), start: point, destination: nil, end: nil)
        let context = context.with(\.pointerPath, path)
        let reply = await context.holding(\.looking, verb == .scroll) { context in
            if let pressed {
                return await performPointer(
                    "click", at: point, to: nil, saying: spokenTarget, destination: nil, before: before,
                    excluding: candidate.excludedFrames, seconds: nil, holding: holding, button: button,
                    attention: attention, pressed: pressed
                , turn: turn, context: context)
            }
            return await performHand(
                body: body,
                description: (button == "right" ? (verb == .open ? "Double-right-clicked" : "Right-clicked")
                    : Self.pastTense(verb, direction: direction)) + " " + spokenTarget + ".",
                unverifiedDescription: verb == .scroll
                    ? "Tried to scroll \(direction.rawValue) in \(spokenTarget)."
                    : nil,
                attention: attention,
                before: before,
                afterPart: candidate.physicalOnly ? "visual surface" : nil
            , turn: turn, context: context)
        }
        var detail = reply.detail
        detail["verb"] = .string(verb.rawValue)
        if let button { detail["button"] = .string(button) }
        detail["target"] = .string(target)
        detail["matched"] = .string(Self.name(candidate))
        return MacFourVerbsReply(ok: reply.ok, text: reply.text, detail: detail)
    }
    static func earlierView(_ render: String) -> String {
        "The view below was read before this act; it may have changed since.\n" + render
    }
    static func inputLeftTheHand(_ reply: MacFourVerbsReply) -> Bool {
        reply.ok || (Self.int(reply.detail["requested_events_emitted"]) ?? 0) > 0
            || (Self.int(reply.detail["posted_events"]) ?? 0) > 0 || reply.detail["effects_may_have_occurred"] == .bool(true)
    }
    func performObservedDispatch(
        action: String,
        body: [String: JSONValue],
        description: String,
        before: Sighting?,
        target: String,
        verb: String,
        attention: BurstAttention?,
        turn: Turn, context: MacOperationContext
    ) async -> MacFourVerbsReply {
        let result: MacControlResult
        var request = body
        Self.addAttention(attention, to: &request)
        do {
            result = try await host.dispatch(action: action, body: request, turn: turn, context: context)
        } catch {
            return Self.unknownActionReply(error, operation: "\(verb) \(target)", app: before?.appName)
        }
        guard result.ok else {
            return MacFourVerbsReply(
                ok: false,
                text: """
                    \(Self.object(result.output)["effects"] == .string("none") ? "Nothing was done" : "Not known to have worked"): \(verb) \"\(target)\". \
                    \(Self.string(Self.object(result.output)["detail"])
                        ?? Self.string(Self.object(result.output)["guidance"]).map { (result.error ?? "refused") + ": " + $0 }
                        ?? result.error ?? "The Mac refused the action.")
                    """ + (before.map { "\n" + Self.earlierView($0.render) } ?? ""),
                detail: Self.operationDetail(result, app: before?.appName).merging(["error": .string(result.error ?? "refused")]) { current, _ in current }
            )
        }
        return await observedReply(result: result, description: description, before: before, turn: turn, context: context)
    }

    func performHand(
        body: [String: JSONValue],
        description: String,
        unverifiedDescription: String? = nil,
        attention: BurstAttention? = nil,
        before: Sighting?,
        afterPart: String? = nil,
        pointerTarget: String? = nil,
        pressed: ActTarget? = nil,
        confirm: Bool = true,
        turn: Turn, context: MacOperationContext
    ) async -> MacFourVerbsReply {
        if !context.holdsActSerial {
            guard await MacActSerial.shared.acquire(context: context) else {
                return .init(ok: false, text: "The action was cancelled before it started.", detail: ["error": .string("cancelled")])
            }
            await MacActSerial.shared.ownInputs(context.driver)
            let reply = await context.holding(\.holdsActSerial, true) {
                context in await performHand(body: body, description: description, unverifiedDescription: unverifiedDescription,
                    attention: attention, before: before, afterPart: afterPart, pointerTarget: pointerTarget,
                    pressed: pressed, confirm: confirm, turn: turn, context: context)
            }
            return await settle {
                await MacActSerial.shared.release()
                return reply
            }
        }
        let result: MacControlResult
        var request = body
        Self.addAttention(attention, to: &request)
        request["defer_visual_verification"] = .bool(true)
        var context = context.with(\.sightedHandWindow, before?.window)
        if let before, context.keyFocus == nil {
            context.keyFocus = KeyFocus(expected: before.inputFocus, window: before.window)
        }
        let surface = pressed == nil ? nil : MacWindowSurface(before?.window, context: context)
        do {
            result = try await host.dispatch(action: "hand", body: request, turn: turn, context: context)
        } catch {
            return Self.unknownActionReply(error, operation: "the requested input", app: before?.appName)
        }
        guard result.ok else {
            let output = Self.object(result.output)
            var dragged: (words: String, detail: JSONValue)?
            if confirm, context.keyBurst == nil,
               (Self.int(output["requested_events_emitted"]) ?? Self.int(output["posted_events"]) ?? 0) > 0,
               !Task.isCancelled, !context.expired, context.driver?.allowsInput(context: context) != false,
               result.error?.hasPrefix("human_takeover:") != true, result.error != MacControl.personActive {
                let after = await sight(part: afterPart, pid: context.pointerPath?.landing?.pid, turn: turn, context: context.with(\.observingActResult, true))
                completedObservation(after, before: before, verified: Self.hasMechanicalEvidence(output),
                    imageTargeted: body["image_frame"] != nil, point: context.pointerPath?.start, turn: turn, context: context)
                if case .seen(let seen) = after { dragged = Self.dragged(after: seen, path: context.pointerPath) }
            }
            var detail = Self.operationDetail(result, app: before?.appName).merging(["error": .string(result.error ?? "refused")]) { current, _ in current }
            if let dragged { detail["dragged"] = dragged.detail }
            let refused = Self.object(result.output)
            let sent = Self.int(refused["requested_events_emitted"])
            let words: String? = Self.string(refused["guidance"]) ?? Self.string(refused["note"]) ?? Self.string(refused["detail"])
                ?? result.error.map { Self.refusalWords($0, sent: sent) }
            return MacFourVerbsReply(
                ok: false,
                text: """
                    \(refused["effects"] == .string("none") ? "Nothing was done." : "That is not known to have worked.") \
                    \(words ?? "The Mac refused the action.")
                    """
                    + (dragged.map { " " + $0.words } ?? "")
                    + (before.map { "\n" + Self.earlierView($0.render) } ?? ""),
                detail: detail
            )
        }
        guard confirm, context.keyBurst == nil else {
            return MacFourVerbsReply(ok: Self.object(result.output)["status"] != .string("acted_mismatch"),
                text: description, detail: Self.operationDetail(result))
        }
        let pictured: (target: ActTarget, was: MacWindowThing)? = context.pointerPath?.picture?.click.flatMap { click in
            let output = Self.object(result.output)
            guard output["hit_window_matched"] == .bool(true), (Self.int(output["requested_events_emitted"]) ?? 0) > 0,
                  output["status_reason"] != .string("opened_behind") else { return nil }
            return before.flatMap { click.pressed(in: $0) }
        }
        let reply = await observedReply(
            result: result,
            description: description,
            unverifiedDescription: unverifiedDescription,
            before: before,
            afterPart: afterPart,
            pointerTarget: pointerTarget,
            pressed: pressed ?? pictured?.target, surface: surface,
            imageTargeted: body["image_frame"] != nil,
            point: body["x"]?.doubleValue.flatMap { x in body["y"]?.doubleValue.flatMap { MacPointerPosition(x: x, y: $0) } }
        , turn: turn, context: context)
        guard let pictured, let before, reply.ok, Self.didAsDeclared(reply), reply.detail["observed_after"] == .bool(true),
              let after = context.actSight?.last, after.percept != nil, after.window?.nativeWindow != nil else { return reply }
        return await learned(reply, handle: pictured.target.handle, byPointer: true, before: before, was: pictured.was, context: context)
    }
    package static func unknownVerb(_ rawVerb: String, target: String) -> MacFourVerbsReply? {
        var name = parseVerb(rawVerb).0
        if name == "press" { name = pressMeansKey(target) ? "key" : "click" }
        guard MacActVerb(rawValue: name) == nil, PhysicalVerb(rawValue: name) == nil else { return nil }
        let verbs = Self.actionVerbs
        return MacFourVerbsReply(
            ok: false,
            text: "No \"\(rawVerb.trimmingCharacters(in: .whitespacesAndNewlines))\" verb. Use: "
                + verbs.joined(separator: ", ") + ". Nothing moved.",
            detail: ["error": .string("unknown_verb"), "verb": .string(rawVerb)]
        )
    }
    static func keySpec(_ target: String) -> String? {
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        for prefix in ["key ", "key:", "chord ", "chord:"] where lower.hasPrefix(prefix) {
            let suffix = trimmed.dropFirst(prefix.count)
            if prefix == "key:", Int(suffix.prefix(while: { !$0.isWhitespace })) != nil { return trimmed }
            return suffix.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nil
    }
}
