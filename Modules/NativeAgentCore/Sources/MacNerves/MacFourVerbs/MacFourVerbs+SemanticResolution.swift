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
// Blueprint: | `MacFourVerbs+SemanticResolution.swift` | `MacFourVerbs`: `typeWithoutTarget`, `sightAndResolve`, `noMatchReply`, `ambiguousReply` (a named act's sight: targetless typing at focus, the fresh read held to its window, name resolution with motion samples and bare fields; no match, which offers the nearest of the window, the control memory and the menus in one order, and ambiguity answer without acting, through `MacFourVerbs+Choices.swift`) |
extension MacFourVerbs {
    func typeWithoutTarget(verb: MacActVerb, target: String, text: String?, carry: SightCarry?, expect: SeatExpectation?,
                           attention: BurstAttention?, turn: Turn, context: MacOperationContext) async -> MacFourVerbsReply? {
        if verb == .type, target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let text {
            var before = await carry?.take(app: nil, expectedPid: expect?.pid, turn: turn, context: context)
            if before == nil {
                switch await sight(part: nil, turn: turn, context: context) {
                case .seen(let hit): before = hit
                case .blind(let reply): guard Self.showsNoWindow(reply.detail) else { return reply }
                }
            }
            return await typeKeystrokes(text, into: "whatever has focus", before: before,
                                        attention: attention, turn: turn, context: context)
        }
        return nil
    }

    func sightAndResolve(verb: MacActVerb, rawVerb: String, target: String, text: String?, mode: MacTypeMode,
                         expect: SeatExpectation?, carry: SightCarry?, attention: BurstAttention?,
                         firstSighted: (label: String, kind: String, window: MacAXWindowIdentity)?, turn: Turn, context: MacOperationContext)
        async -> ActOnceStep<(sighting: Sighting, resolution: Resolution, reobservedAfterTransientMiss: Bool,
                              bareFields: [ActTarget], bareFieldHit: Bool)> {
        var sighting: Sighting
        let carried = await carry?.take(app: nil, expectedPid: expect?.pid, turn: turn, context: context)
        func resolve(_ targets: [ActTarget], in view: Sighting) -> Resolution {
            verb == .scroll ? Self.resolveScrollTarget(target, among: targets, viewport: view.visibleFrame ?? view.windowFrame)
                : verb == .dismiss ? Self.resolveDismissTarget(target, among: targets, modal: view.percept?.modal)
                : Self.resolve(target, among: targets, pressing: [.click, .select, .toggle, .open].contains(verb))
        }
        let needsFreshVisual = carried.map { view in
            if case .hit(let hit) = resolve(view.targets, in: view) {
                return (hit.isSupplemental || hit.physicalOnly) && hit.sourceAXPath == nil
            }
            return false
        } ?? false
        if let carried, !needsFreshVisual {
            sighting = carried
        } else {
            switch await sight(part: nil, seek: verb == .scroll || Self.isMenuPath(target) ? nil : target, turn: turn,
                               context: context) {
            case .blind(let reply):
                if mode == .replace, reply.detail["status"] == .string("in_process_route") {
                    return .reply(Self.ownAppRoute(verb: rawVerb, target: target, text: text))
                }
                if Self.isMenuPath(target), Self.menuVerbs.contains(verb), Self.showsNoWindow(reply.detail) {
                    return .reply(await menuPressNoWindow(target, turn: turn, context: context))
                }
                return .reply(reply)
            case .seen(let hit): sighting = hit
            }
        }
        if let expect, sighting.pid != expect.pid
            || (expect.frame != nil && !MacAXWindowIdentity.rectsMatch(expect.frame, sighting.windowFrame)) {
            return .reply(MacFourVerbsReply(
                ok: false,
                text: "The window changed before I could act (front_window_changed), so I haven't touched anything.\n"
                    + sighting.render,
                detail: ["error": .string(sighting.pid != expect.pid ? "owner_changed_apps" : "front_window_changed")]
            ))
        }
        if let first = firstSighted, let outside = Self.outsideSightedWindow(first.window, sighting, target: target, context: context) { return .reply(outside) }
        if verb == .goToFolder, target.isEmpty {
            guard let window = sighting.window?.nativeWindow, let panels = MacFilePanel.on(window, context: context),
                  let panel = panels.first else {
                return .reply(.init(ok: false, text: "I can't find an open or save panel in this window. Nothing was sent.",
                    detail: ["error": .string("file_panel_unavailable"), "effects": .string("none")]))
            }
            guard panels.count == 1 else {
                return .reply(.init(ok: false, text: "I found several file panels. Name a control in the one you mean as target.",
                    detail: ["error": .string("file_panel_ambiguous"), "effects": .string("none")]))
            }
            let hit = sighting.targets.first { candidate in
                guard !candidate.isSupplemental, !candidate.secret, candidate.enabled == true,
                      let path = candidate.sourceAXPath, let native = sighting.nativeTargets[path]?.identity else { return false }
                return panel.controls.contains(native)
            }
            guard !panel.asks, let hit else {
                let words = panel.asks ? "I need the panel's question settled first." : "I can't read the panel's controls."
                return .reply(.init(ok: false, text: words + " Nothing was sent.",
                    detail: ["error": .string("file_panel_unavailable"), "effects": .string("none")]))
            }
            return .ready((sighting, .hit(hit), false, [], true))
        }
        if Self.isMenuPath(target),
           let menu = await menuCommandReply(target, verb: verb, seen: sighting, turn: turn, context: context) {
            return .reply(menu)
        }
        let view = sighting
        let acquisition = await reacquireSight(for: target, sighting: &sighting, turn: turn, context: context) {
            if case .none = resolve($0, in: view) { return true }
            return false
        }
        if let reply = acquisition.reply { return .reply(reply) }
        let acquisitionSamples = acquisition.samples
        let reobservedAfterTransientMiss = acquisitionSamples > 0
        var resolution = resolve(sighting.targets, in: sighting)
        if verb == .click || verb == .open {
            let sampledApp = sighting.bundleIdentifier ?? sighting.appName
            for _ in 0..<max(0, 2 - acquisitionSamples) {
                guard case .hit(let candidate) = resolution,
                      candidate.physicalOnly, candidate.motionUncertain else { break }
                switch await sight(part: nil, turn: turn, context: context) {
                case .blind(let reply): return .reply(reply)
                case .seen(let refreshed):
                    guard (refreshed.bundleIdentifier ?? refreshed.appName) == sampledApp else {
                        return .reply(MacFourVerbsReply(
                            ok: false,
                            text: "The app changed while I was observing motion. I haven't clicked.\n" + refreshed.render,
                            detail: ["error": .string("motion_sampling_app_changed")]
                        ))
                    }
                    sighting = refreshed
                    resolution = Self.resolve(target, among: refreshed.targets, pressing: [.click, .select, .toggle, .open].contains(verb))
                }
            }
        }
        if let first = firstSighted, let outside = Self.outsideSightedWindow(first.window, sighting, target: target, context: context) { return .reply(outside) }
        var bareFields: [ActTarget] = []
        var bareFieldHit = false
        func unanswered(exact: Bool) -> Bool {
            switch resolution {
            case .none: return true
            case .hit(let candidate): return !candidate.regionOnly && !Self.answers(target, candidate, exact: exact)
            case .ambiguous: return false
            }
        }
        let missed = unanswered(exact: false)
        if unanswered(exact: Self.committingVerbs.contains(verb)), verb != .scroll, let bare = Self.bareField(target, in: sighting) {
            if let hit = bare.hit { resolution = .hit(hit); bareFieldHit = true } else { bareFields = bare.candidates }
        }
        if mode == .replace, missed, verb == .type, let text, firstSighted == nil, Self.typesAtFocus(target, in: sighting) {
            let focused = sighting.targets.first { !$0.isSupplemental && $0.sourceAXPath == sighting.focusPath }
            return .reply(await typeKeystrokes(text, into: focused.map(Self.name) ?? "the focused element",
                                        before: sighting, attention: attention, turn: turn, context: context))
        }
        return .ready((sighting, resolution, reobservedAfterTransientMiss, bareFields, bareFieldHit))
    }

    func noMatchReply(_ once: ActOnce, sighting: Sighting, context: MacOperationContext) -> MacFourVerbsReply {
        let needle = Self.offerWords(once.target)
        if once.verb == .dismiss, needle.isEmpty {
            return MacFourVerbsReply(ok: false, text: "No sheet, dialog or popover stands in front here, so there was nothing to dismiss.\n" + sighting.render,
                detail: ["error": .string("nothing_to_dismiss"), "effects": .string("none")])
        }
        let nearest = Self.nearest(to: needle, among: sighting.targets, ways: once.ways, beyond: once.commands?.offers ?? [])
        var line = "Nothing on this screen is called \"\(once.target)\"."
        if once.bareFields.count > 1 {
            line += " Fields here, none focused: " + once.bareFields.map(Self.recoveryName).joined(separator: " · ") + " — name one."
        } else if !nearest.isEmpty {
            line += " Nearest first: " + nearest.joined(separator: " · ") + "."
        } else if sighting.targets.contains(where: { $0.label?.isEmpty == false }) {
            line += " Nothing here has a name like it either."
        } else {
            line += " Nothing here is named at all — the screen below is everything I can read."
        }
        let hint = Self.elsewhere(once, includingWays: false)
        line += hint.text
        if let without = MacAppAbilities.line(for: sighting.bundleIdentifier, dataRoot: context.dataRoot) { line += " " + without }
        if Self.isThin(sighting) {
            line += " This window exposes almost nothing to accessibility, so a name can't reach it:"
                + " look at this app again (it attaches the window's image when accessibility is thin)"
                + " and act on the visual target it lists."
        }
        return MacFourVerbsReply(
            ok: false,
            text: line + "\n" + sighting.render,
            detail: hint.detail.merging([
                "error": .string("no_match"),
                "target": .string(once.target),
                "dynamic_reobserved": .bool(once.reobservedAfterTransientMiss),
            ]) { _, new in new }
        )
    }

    static func isThin(_ sighting: Sighting) -> Bool {
        sighting.targets.count(where: { !($0.label ?? "").isEmpty && !["window", "web area"].contains($0.kind) }) < 3
    }

    func ambiguousReply(_ once: ActOnce, sighting: Sighting, candidates: [ActTarget]) -> MacFourVerbsReply {
        let listed = Self.choices(candidates, in: sighting)
        let qualified = candidates.compactMap { candidate -> String? in
            guard let label = candidate.label, !label.isEmpty else { return nil }
            let phrase = label + " " + candidate.kind
            guard case .hit(let hit) = Self.resolve(phrase, among: sighting.targets),
                  hit == candidate else { return nil }
            return "target:\"\(phrase)\""
        }
        let guidance = qualified.count == candidates.count
            ? " Use " + qualified.joined(separator: " or ")
                + " with the same app and verb. The trailing role selects that kind of control."
            : ""
        return MacFourVerbsReply(
            ok: false,
            text: "\(candidates.count) things match \"\(once.target)\": "
                + listed.text
                + ". Which one? I haven't touched anything." + Self.elsewhere(once).text + listed.guidance + guidance + "\n" + sighting.render,
            detail: [
                "error": .string("ambiguous"),
                "target": .string(once.target),
                "effects": .string("none"),
                "candidates": listed.detail,
            ]
        )
    }
}
