import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MacFourVerbs+Reaching.swift` | `MacFourVerbs`: `reach`: one reading of the app’s controls feeds both directions and an exact walk. Each opener must open again. The final act uses the control just seen and every end carries the receipts along the way |

extension MacFourVerbs {
    func reach(_ once: ActOnce, from sighting: Sighting, turn: Turn, context: MacOperationContext) async -> MacFourVerbsReply? {
        guard !context.reaching, once.menus, let app = sighting.bundleIdentifier, let pid = sighting.pid else { return nil }
        let known: [MacKnownControl]
        do { known = try await MacControlMemory.shared.controls(app: app) }
        catch {
            once.remembered = " I couldn't read the controls I remember for this app: \(error.localizedDescription)."
            return nil
        }
        guard !known.isEmpty else { return nil }
        let visible = Set(sighting.places)
        let enabled = Set(sighting.targets.filter { !$0.isPlaced && $0.enabled == true }.map(\.handle))
        let ways = MacControlWays(known: known, visible: visible, enabled: Set(visible.filter { enabled.contains($0.handle) }),
                                  thing: MacWindowThing.read(pid: pid, context: context))
        once.ways = ways
        guard once.verb != .scroll, once.firstSighted == nil, once.bareFields.isEmpty, let movement = context.movement,
              Self.namesControl(once.target), !Self.normalize(Self.stripRoleWords(once.target)).isEmpty else { return nil }
        let matches = ways.places.filter { place in
            Self.answers(once.target, ActTarget(handle: place.handle, label: place.name, kind: place.kind, ordinal: nil, enabled: true), exact: true)
        }
        guard let first = matches.first else { return nil }
        if matches.count > 1 {
            let choices = matches.map { ways.way(to: $0) }
            let candidates: [JSONValue] = choices.map { choice in
                .object(["name": .string(choice.goal.name), "kind": .string(choice.goal.kind),
                         "behind": .string(choice.steps[0].place.name)])
            }
            let directions = choices.map(ways.direction).joined(separator: " · ")
            return .init(ok: false, text: "I know \(matches.count) places called \"\(once.target)\": \(directions). I haven't pressed anything.\n" + sighting.render,
                detail: ["error": .string("ambiguous"), "target": .string(once.target), "effects": .string("none"), "candidates": .array(candidates)])
        }
        let way = ways.way(to: first)
        guard way.available else {
            once.ways = nil
            once.remembered = " I remember \(ways.direction(way))."
            return nil
        }
        if let doubt = ways.doubt(on: way) {
            return .init(ok: false, text: "I know \(ways.direction(way)). I haven't pressed anything.\n" + sighting.render,
                detail: ["error": .string("behind_a_deed"), "target": .string(once.target), "behind": .string(doubt.place.name),
                         "way": .array(way.steps.map { .string($0.place.name) }), "effects": .string("none")])
        }
        guard way.steps.count <= movement.spare else {
            once.ways = nil
            once.remembered = " I know \(ways.direction(way)), more presses than this act has left."
            return nil
        }
        return await walk(way, in: ways.version, for: once, from: sighting, movement: movement, turn: turn, context: context)
    }

    private struct Passage {
        var names: [String] = []
        private var emitted: Int64 = 0
        private var delivered = false
        private var attempted = false
        private var outcomes: [JSONValue] = []
        private var errors: [String] = []

        var said: String { names.map { "\"\($0)\"" }.joined(separator: ", then ") }

        mutating func add(_ reply: MacFourVerbsReply) {
            let own = array(reply.detail["ax_outcomes"])
            let receipts = [JSONValue.object(reply.detail)] + own
            emitted += int(reply.detail["requested_events_emitted"]) ?? int(reply.detail["posted_events"]) ?? 0
            delivered = delivered || bool(reply.detail["ax_delivered"]) == true || receipts.contains(where: MacAXActOutcome.wasSent)
            attempted = attempted || receipts.contains { bool(object($0)["ax_emission_attempted"]) == true }
            outcomes += own
            if let failed = string(reply.detail["operation_record_error"]) { errors.append(failed) }
        }

        func ending(_ reply: MacFourVerbsReply, lead: String = "") -> MacFourVerbsReply {
            var whole = self
            whole.add(reply)
            var detail = reply.detail
            detail["went_through"] = .array(names.map(JSONValue.string))
            if whole.emitted > 0 { detail["requested_events_emitted"] = .int(whole.emitted) }
            if whole.delivered { detail["ax_delivered"] = .bool(true) }
            if whole.attempted { detail["ax_emission_attempted"] = .bool(true) }
            if !whole.outcomes.isEmpty { detail["ax_outcomes"] = .array(whole.outcomes) }
            if !whole.errors.isEmpty { detail["operation_record_error"] = .string(whole.errors.joined(separator: "; ")) }
            if !reply.ok, !names.isEmpty {
                detail["effects_may_have_occurred"] = .bool(true)
                if detail["effects"] == .string("none") { detail["effects"] = .string("unknown") }
            }
            return .init(ok: reply.ok, text: lead + reply.text, detail: detail)
        }
    }

    private func walk(_ way: MacControlWays.Way, in version: String?, for once: ActOnce, from start: Sighting, movement: Movement, turn: Turn,
                      context: MacOperationContext) async -> MacFourVerbsReply {
        let onTheWay = context.with(\.reaching, true)
        var here = start
        var went = Passage()
        func lead() -> String { went.names.isEmpty ? "" : "On the way to \"\(once.target)\" I pressed " + went.said + ". " }
        func stopped(_ why: String, _ screen: String) -> MacFourVerbsReply {
            went.ending(.init(ok: false, text: why + " I stopped there and did not act on \"\(once.target)\".\n" + screen,
                detail: ["error": .string("way_changed"), "target": .string(once.target), "effects": .string("none")]), lead: lead())
        }
        for (index, step) in way.steps.enumerated() {
            guard !Task.isCancelled, !context.expired, context.driver?.allowsInput(context: context) != false else {
                return stopped("The act was stopped.", here.render)
            }
            let name = step.place.name
            let next = way.steps.indices.contains(index + 1) ? way.steps[index + 1].place : way.goal
            movement.pressing()
            movement.spend()
            context.actSight?.last = nil
            var pressed: MacFourVerbsReply
            if let path = step.menuPath {
                pressed = await pressMenu(path, screen: "\n" + here.render, before: here, turn: turn, context: onTheWay)
            } else {
                guard let target = here.target(at: step.place), target.enabled == true, let window = here.window else {
                    return stopped("\"\(name)\" can't be pressed now.", here.render)
                }
                pressed = await actOnHit(Self.press(target, named: name, in: window, for: once), sighting: here, candidate: target,
                                         turn: turn, context: onTheWay)
            }
            var after = context.actSight?.last
            if pressed.ok, after?.places.contains(next) != true,
               case .seen(let again) = await sight(part: nil, pid: start.pid, turn: turn, context: context.with(\.observingActResult, true)) {
                context.actSight?.last = again
                after = again
            }
            if let press = movement.takePress() { pressed = await remembering(press, pressed, after: after, context: context) }
            pressed = await settledBySight(pressed, context: context)
            guard pressed.ok else {
                var detail = pressed.detail
                detail["way_to"] = .string(once.target)
                return went.ending(.init(ok: false, text: pressed.text, detail: detail), lead: lead())
            }
            went.add(pressed)
            went.names.append(name)
            guard let landed = after else { return stopped("The screen could not be read after \"\(name)\".", pressed.text) }
            guard landed.pid == start.pid, landed.places.contains(next) else {
                return stopped("\"\(name)\" did not show \"\(next.name)\" as it did "
                    + (step.isKnown(in: version) ? "before." : "before, which was not known to be in this version of the app."), landed.render)
            }
            if let deed = movement.change?.deeds.first {
                return stopped("This time \"\(name)\" \(deed.words), which it had not done before.", landed.render)
            }
            guard movement.change?.opened == true else {
                return stopped("This time I could not see that \"\(name)\" only opened something.", landed.render)
            }
            here = landed
        }
        guard let target = here.target(at: way.goal), let window = here.window else {
            return stopped("\"\(way.goal.name)\" can't be reached now.", here.render)
        }
        movement.pressing()
        once.firstSighted = (target.label ?? way.goal.name, target.kind, window)
        let reply = await actOnHit(once, sighting: here, candidate: target, turn: turn, context: context)
        return went.ending(reply, lead: "Went through " + went.said + ". ")
    }

    private static func press(_ target: ActTarget, named name: String, in window: MacAXWindowIdentity, for once: ActOnce) -> ActOnce {
        let label = target.label ?? name
        let press = ActOnce(rawVerb: MacActVerb.click.rawValue, target: label, text: nil, mode: .replace, destination: nil, destinationApp: nil,
            seconds: nil, holding: nil, rawButton: nil, scrollAmount: nil, attention: once.attention, expect: nil, carry: once.carry, commitFollows: false,
            menus: false, place: nil, firstSighted: (label, target.kind, window), amount: 0, button: nil, direction: .down, verb: .click,
            reobservedAfterTransientMiss: false, bareFields: [], bareFieldHit: false)
        press.ways = once.ways
        return press
    }
}

extension MacFourVerbs.Sighting {
    var places: [MacKnownControl.Place] {
        guard let percept, let windowKind else { return [] }
        return MacKnownControl.controls(in: percept, window: windowKind, document: nil)
    }

    func target(at place: MacKnownControl.Place) -> MacFourVerbs.ActTarget? {
        guard places.contains(place) else { return nil }
        return targets.first { !$0.isPlaced && $0.handle == place.handle }
    }
}
