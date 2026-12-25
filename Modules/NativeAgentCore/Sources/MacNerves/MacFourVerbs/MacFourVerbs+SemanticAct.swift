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
// Blueprint: | `MacFourVerbs+SemanticAct.swift` | `actOnce`: admit, sight (`MacFourVerbs+SemanticResolution.swift`), a name the window does not answer exactly is reached out of view (`MacFourVerbs+Reaching.swift`), then pressed as the one menu command it is (`MacFourVerbs+MenuCommands.swift`), hit (`MacFourVerbs+SemanticHit.swift`); the Dock's items are named without a look |
extension MacFourVerbs {
    static let changedBeforeActing: Set<String> = ["ax_evidence_unavailable", "window_evidence_unavailable", "handle_drifted",
        "frame_window_gone", MacAccessibilityActuator.pathNotFoundError]

    static func outsideSightedWindow(_ first: MacAXWindowIdentity, _ sighting: Sighting, target: String, context: MacOperationContext) -> MacFourVerbsReply? {
        guard let now = sighting.window, now.pid == first.pid, let native = first.nativeWindow, now.nativeWindow == native
        else {
            if first.closed(context: context) == true { return sightedWindowClosed(target, screen: "\n" + sighting.render) }
            return MacFourVerbsReply(ok: false,
                text: "The screen changed before I could act, and the window \(sightedIn(target)) is no longer the one I can see. "
                    + "I haven't touched anything.\n" + sighting.render,
                detail: ["error": .string("sighted_window_changed"), "target": .string(target), "effects": .string("none")])
        }
        guard first.holds(now.document) else {
            return MacFourVerbsReply(ok: false,
                text: "The screen changed before I could act, and the window \(sightedIn(target)) now shows another document. "
                    + "I haven't touched anything.\n" + sighting.render,
                detail: ["error": .string("sighted_window_changed"), "target": .string(target), "effects": .string("none")])
        }
        return nil
    }
    private static func sightedIn(_ target: String) -> String { target.isEmpty ? "I looked at" : "I first found \"\(target)\" in" }
    static func sightedWindowClosed(_ target: String, screen: String) -> MacFourVerbsReply {
        MacFourVerbsReply(ok: false, text: "The window \(sightedIn(target)) has closed, so I haven't touched anything." + screen,
            detail: ["error": .string("sighted_window_closed"), "target": .string(target), "effects": .string("none")])
    }

    enum ActOnceStep<Found> {
        case reply(MacFourVerbsReply)
        case ready(Found)
    }

    final class ActOnce {
        let rawVerb: String
        let target: String
        let text: String?
        let mode: MacTypeMode
        let destination: String?
        let destinationApp: String?
        let seconds: Double?
        let holding: String?
        let rawButton: String?
        let scrollAmount: Int?
        let attention: BurstAttention?
        let expect: SeatExpectation?
        let carry: SightCarry?
        let commitFollows: Bool
        let menus: Bool
        let place: MacImagePlace?
        var firstSighted: (label: String, kind: String, window: MacAXWindowIdentity)?
        let amount: Int
        let button: String?
        let direction: ScrollDirection
        let verb: MacActVerb
        let reobservedAfterTransientMiss: Bool
        let bareFields: [ActTarget]
        let bareFieldHit: Bool
        var ways: MacControlWays?
        var remembered = ""
        var commands: MenuLookup?

        init(rawVerb: String, target: String, text: String?, mode: MacTypeMode, destination: String?, destinationApp: String?, seconds: Double?,
             holding: String?, rawButton: String?, scrollAmount: Int?, attention: BurstAttention?,
             expect: SeatExpectation?, carry: SightCarry?, commitFollows: Bool, menus: Bool, place: MacImagePlace?,
             firstSighted: (label: String, kind: String, window: MacAXWindowIdentity)?, amount: Int, button: String?, direction: ScrollDirection,
             verb: MacActVerb, reobservedAfterTransientMiss: Bool, bareFields: [ActTarget], bareFieldHit: Bool) {
            self.rawVerb = rawVerb
            self.target = target
            self.text = text
            self.mode = mode
            self.destination = destination
            self.destinationApp = destinationApp
            self.seconds = seconds
            self.holding = holding
            self.rawButton = rawButton
            self.scrollAmount = scrollAmount
            self.attention = attention
            self.expect = expect
            self.carry = carry
            self.commitFollows = commitFollows
            self.menus = menus
            self.place = place
            self.firstSighted = firstSighted
            self.amount = amount
            self.button = button
            self.direction = direction
            self.verb = verb
            self.reobservedAfterTransientMiss = reobservedAfterTransientMiss
            self.bareFields = bareFields
            self.bareFieldHit = bareFieldHit
        }
    }

    func actOnce(
        verb rawVerb: String,
        target: String,
        text: String?,
        mode: MacTypeMode,
        to destination: String?,
        toApp destinationApp: String?,
        seconds: Double?,
        holding: String?,
        button rawButton: String?,
        scrollAmount: Int?,
        attention: BurstAttention?,
        app: String? = nil,
        expect: SeatExpectation? = nil,
        carry: SightCarry? = nil,
        commitFollows: Bool = false,
        menus: Bool = true,
        place: MacImagePlace? = nil,
        firstSighted: (label: String, kind: String, window: MacAXWindowIdentity)? = nil,
        turn: Turn, context: MacOperationContext
    ) async -> MacFourVerbsReply {
        let admitted: (rawButton: String?, target: String, amount: Int, button: String?, direction: ScrollDirection, verb: MacActVerb)
        switch await admitActOnce(verb: rawVerb, target: target, text: text, mode: mode, to: destination, toApp: destinationApp, seconds: seconds,
                                  holding: holding, button: rawButton, scrollAmount: scrollAmount, attention: attention, app: app,
                                  expect: expect, carry: carry, place: place, turn: turn, context: context) {
        case .reply(let reply): return reply
        case .ready(let ready): admitted = ready
        }
        let rawButton = admitted.rawButton, target = admitted.target, verb = admitted.verb
        if let reply = await typeWithoutTarget(verb: verb, target: target, text: text, carry: carry, expect: expect,
                                               attention: attention, turn: turn, context: context) { return reply }

        let sighted: (sighting: Sighting, resolution: Resolution, reobservedAfterTransientMiss: Bool, bareFields: [ActTarget],
                    bareFieldHit: Bool)
        switch await sightAndResolve(verb: verb, rawVerb: rawVerb, target: target, text: text, mode: mode, expect: expect,
                                     carry: carry, attention: attention, firstSighted: firstSighted, turn: turn, context: context) {
        case .reply(let reply): return reply
        case .ready(let ready): sighted = ready
        }
        let once = ActOnce(rawVerb: rawVerb, target: target, text: text, mode: mode, destination: destination, destinationApp: destinationApp,
            seconds: seconds, holding: holding, rawButton: rawButton, scrollAmount: scrollAmount, attention: attention,
            expect: expect, carry: carry, commitFollows: commitFollows, menus: menus, place: place, firstSighted: firstSighted, amount: admitted.amount,
            button: admitted.button, direction: admitted.direction, verb: verb, reobservedAfterTransientMiss: sighted.reobservedAfterTransientMiss,
            bareFields: sighted.bareFields, bareFieldHit: sighted.bareFieldHit)
        let seen = sighted.sighting
        if !Self.isAnswered(once, by: sighted.resolution) {
            if let reply = await reach(once, from: seen, turn: turn, context: context) { return reply }
            once.commands = await menuCommands(once, turn: turn, context: context)
            if let command = Self.commandToPress(once, in: seen, context: context) {
                return await pressMenu(command, screen: "\n" + seen.render, before: seen, turn: turn, context: context)
            }
        }
        switch sighted.resolution {
        case .none: return noMatchReply(once, sighting: seen, context: context)
        case .ambiguous(let candidates): return ambiguousReply(once, sighting: seen, candidates: candidates)
        case .hit(let candidate): return await actOnHit(once, sighting: seen, candidate: candidate, turn: turn, context: context)
        }
    }

    private static func isAnswered(_ once: ActOnce, by resolution: Resolution) -> Bool {
        func exactly(_ candidate: ActTarget) -> Bool { candidate.regionOnly || answers(once.target, candidate, exact: true) }
        switch resolution {
        case .none: return false
        case .hit(let candidate): return once.bareFieldHit || !committingVerbs.contains(once.verb) || exactly(candidate)
        case .ambiguous(let candidates): return !committingVerbs.contains(once.verb) || candidates.contains(where: exactly)
        }
    }

    func admitActOnce(
        verb rawVerb: String, target: String, text: String?, mode: MacTypeMode, to destination: String?, toApp destinationApp: String?,
        seconds: Double?, holding: String?, button rawButton: String?, scrollAmount: Int?, attention: BurstAttention?, app: String?,
        expect: SeatExpectation?, carry: SightCarry?, place: MacImagePlace?, turn: Turn, context: MacOperationContext
    ) async -> ActOnceStep<(rawButton: String?, target: String, amount: Int, button: String?, direction: ScrollDirection, verb: MacActVerb)> {
        let rawButton = Self.isRightClick(rawVerb) ? "right" : rawButton
        let parsedVerb = Self.parseVerb(rawVerb)
        var verbName = parsedVerb.0
        let parsedDirection = parsedVerb.1
        if mode == .append, verbName != "type" || target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .reply(MacFourVerbsReply(ok: false,
                text: "Append requires type and a named text target; nothing was typed.",
                detail: ["error": .string("append_requires_named_type")]))
        }
        if verbName == "press" { verbName = Self.pressMeansKey(target) ? "key" : "click" }
        let target = verbName == "key" && (try? MacKeySyntax.parseChords(Self.keySpec(target) ?? target)) == nil
            && text.map(Self.pressMeansKey) == true ? text ?? target
            : target
        let docked = app.map(MacDockItems.answers) == true
        let namedDestinationApp = destinationApp
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { $0.isEmpty ? nil : $0 }
        if let namedDestinationApp {
            guard place == nil else {
                return .reply(MacFourVerbsReply(ok: false,
                    text: "A point is in the window its image shows, so to_app doesn't apply to it. Nothing was sent.",
                    detail: ["error": .string("to_app_with_point")]))
            }
            guard verbName == PhysicalVerb.drag.rawValue else {
                return .reply(MacFourVerbsReply(
                    ok: false,
                    text: MacCrossAppDrag.verbNotDraggableWords(verbName),
                    detail: ["error": .string(MacCrossAppDrag.verbNotDraggableReason)]
                ))
            }
            guard let destination, !destination.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return .reply(MacFourVerbsReply(
                    ok: false,
                    text: MacCrossAppDrag.missingDestinationWords(namedDestinationApp),
                    detail: ["error": .string(MacCrossAppDrag.missingDestinationReason)]
                ))
            }
        }
        let amount = scrollAmount ?? 0
        guard (0...MacScrollEvent.maxLines).contains(amount), amount == 0 || verbName == "scroll" else {
            return .reply(MacFourVerbsReply(ok: false,
                text: "Scroll amount is a number of lines for a scroll, up to \(MacScrollEvent.maxLines), or 0 for the ordinary/default action. I haven't sent input.",
                detail: ["error": .string("invalid_scroll_amount")]))
        }
        let normalizedButton = rawButton?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let button = normalizedButton == "auto" ? nil : normalizedButton
        if let button {
            guard MacMouseButton(rawValue: button) != nil,
                  ["click", "open", "double_click", "drag", "hold"].contains(verbName),
                  !(verbName == "hold" && Self.keySpec(target) != nil) else {
                return .reply(MacFourVerbsReply(
                    ok: false,
                    text: "Use auto for the ordinary action, or left/right on a click, open, drag, or pointer hold. I haven't sent input.",
                    detail: ["error": .string("invalid_mouse_button_action")]
                ))
            }
        }
        let direction: ScrollDirection = {
            guard verbName == MacActVerb.scroll.rawValue else { return parsedDirection }
            let hint = Self.normalize(text ?? "")
            if hint == "up" || hint.contains("scroll up") { return .up }
            if hint == "down" || hint.contains("scroll down") { return .down }
            if hint == "left" || hint.contains("scroll left") { return .left }
            if hint == "right" || hint.contains("scroll right") { return .right }
            return parsedDirection
        }()
        if docked, place == nil {
            return .reply(await actOnDock(target, verb: verbName, button: button, holding: holding, attention: attention, turn: turn, context: context))
        }
        if let place {
            return .reply(await performAtPlace(place, verb: verbName, text: text, direction: direction, scrollAmount: amount, seconds: seconds,
                holding: holding, button: button, before: await carry?.take(app: nil, expectedPid: expect?.pid, turn: turn, context: context),
                attention: attention, turn: turn, context: context))
        }
        if let physical = PhysicalVerb(rawValue: verbName) {
            return .reply(await performPhysical(
                physical,
                target: target,
                destination: destination,
                destinationApp: namedDestinationApp,
                seconds: seconds,
                holding: holding,
                button: button,
                attention: attention,
                carried: await carry?.take(app: nil, expectedPid: expect?.pid, turn: turn, context: context),
                turn: turn, context: context))
        }
        guard let verb = MacActVerb(rawValue: verbName) else {
            return .reply(MacFourVerbsReply(
                ok: false,
                text: "I don't have a \"\(rawVerb.trimmingCharacters(in: .whitespacesAndNewlines))\" "
                    + "hand yet. What I can do: "
                    + Self.actionVerbs.joined(separator: ", ") + ".",
                detail: ["error": .string("unknown_verb"), "verb": .string(rawVerb)]
            ))
        }
        if verb == .type, (text ?? "").isEmpty {
            return .reply(MacFourVerbsReply(
                ok: false,
                text: "Nothing to type — give me the words and I'll put them in \"\(target)\".",
                detail: ["error": .string("missing_text")]
            ))
        }
        if verb == .goToFolder, (text ?? "").isEmpty {
            return .reply(MacFourVerbsReply(ok: false, text: "\(Self.folderNeeds). Nothing was sent.",
                detail: ["error": .string("missing_text"), "effects": .string("none")]))
        }
        return .ready((rawButton, target, amount, button, direction, verb))
    }

    package static let folderNeeds = "go_to_folder needs the folder path in text"
}
