import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MacFourVerbs+ControlMemory.swift` | `MacFourVerbs`: a press is remembered once as it settles, from the last reading the act accepted, whether or not the act was stopped after it, and a control the pointer worked on last in this version is pressed by the pointer again; a walk uses the controls already read for it; a memory that cannot be read or written is said and never fails the act |

extension MacFourVerbs {
    static let rememberedVerbs: Set<MacActVerb> = [.click, .select, .toggle]

    static func namesControl(_ target: String) -> Bool {
        let whole = normalize(target)
        guard !whole.isEmpty, stripWithinTargetAimQualifier(target) == whole else { return false }
        guard let address = ordinalAddress(in: target) else { return true }
        return !address.leads && (address.label != nil || isExactOnlyName(normalize(stripRoleWords(target))))
    }

    static func remembers(_ once: ActOnce, _ candidate: ActTarget) -> Bool {
        rememberedVerbs.contains(once.verb) && !(once.verb == .select && candidate.kind == "popup") && once.holding == nil
            && [nil, "left"].contains(once.button) && !candidate.isPlaced && !candidate.regionOnly && !candidate.physicalOnly
    }

    func pressesByPointer(_ pressed: ActTarget, in sighting: Sighting, ways: MacControlWays?, version: String?) async -> Bool {
        guard !pressed.isPlaced, let app = sighting.bundleIdentifier, let window = sighting.windowKind else { return false }
        let known: MacKnownControl?
        if let ways {
            known = ways.known.first { $0.app == app && $0.place.window == window && $0.place.handle == pressed.handle }
        } else {
            do { known = try await MacControlMemory.shared.control(app: app, window: window, handle: pressed.handle) }
            catch {
                nativeLog("Control memory could not be read: %@", error.localizedDescription)
                return false
            }
        }
        guard let known, known.byPointer, known.landed else { return false }
        return known.isKnown(in: version)
    }

    func onlyOpening(in sighting: Sighting, context: MacOperationContext) async -> [String] {
        guard let app = sighting.bundleIdentifier else { return [] }
        let known: [MacKnownControl]
        do { known = try await MacControlMemory.shared.controls(app: app) }
        catch {
            nativeLog("Control memory could not be read: %@", error.localizedDescription)
            return []
        }
        guard !known.isEmpty, let pid = sighting.pid, let window = sighting.window?.nativeWindow,
              let thing = MacWindowThing.read(pid: pid, context: context), thing.window.value == window else { return [] }
        let here = sighting.places
        return known.filter { $0.isKnown(in: thing.version) && $0.onlyOpens(as: thing.standing) }.compactMap { control in
            if let path = control.menuPath { return path }
            guard here.contains(control.place), case .hit(let hit) = Self.resolve(control.place.name, among: sighting.targets, pressing: true),
                  hit.handle == control.place.handle, Self.answers(control.place.name, hit, exact: true) else { return nil }
            return control.place.name
        }
    }

    func pressLearned(_ reply: MacFourVerbsReply, _ once: ActOnce, _ candidate: ActTarget, byPointer: Bool, before: Sighting,
                      was: MacWindowThing?, context: MacOperationContext) async -> MacFourVerbsReply {
        guard Self.remembers(once, candidate) else { return reply }
        return await learned(reply, handle: candidate.handle, byPointer: byPointer, before: before, was: was, context: context)
    }

    struct SettledPress: Sendable {
        enum Subject: Sendable { case control(handle: String), command(path: String) }
        let subject: Subject
        let byPointer: Bool
        let landed: Bool
        let before: Sighting
        let was: MacWindowThing?
    }

    func learned(_ reply: MacFourVerbsReply, handle: String, byPointer: Bool, before: Sighting, was: MacWindowThing?,
                 context: MacOperationContext) async -> MacFourVerbsReply {
        await learned(reply, of: .control(handle: handle), byPointer: byPointer, before: before, was: was, context: context)
    }

    func learned(_ reply: MacFourVerbsReply, command path: String, before: Sighting, was: MacWindowThing?,
                 context: MacOperationContext) async -> MacFourVerbsReply {
        await learned(reply, of: .command(path: path), byPointer: false, before: before, was: was, context: context)
    }

    private func learned(_ reply: MacFourVerbsReply, of subject: SettledPress.Subject, byPointer: Bool, before: Sighting, was: MacWindowThing?,
                         context: MacOperationContext) async -> MacFourVerbsReply {
        guard let movement = context.movement, reply.ok || Self.outcomeUnknown(reply),
              reply.detail["status"] != .string("acted_on_different_target") else { return reply }
        let press = SettledPress(subject: subject, byPointer: byPointer, landed: reply.ok && Self.didAsDeclared(reply), before: before, was: was)
        guard !context.reaching else {
            movement.hold(press)
            return reply
        }
        return await remembering(press, reply, after: context.actSight?.last, context: context)
    }

    func remembering(_ press: SettledPress, _ reply: MacFourVerbsReply, after: Sighting?, context: MacOperationContext) async -> MacFourVerbsReply {
        guard let movement = context.movement, let pid = press.before.pid else { return reply }
        let settling = context.settling()
        let settled = await settle { () async -> (change: MacControlChange?, same: Bool, trouble: String?) in
            guard let change = MacControlChange(press, after: after, now: MacWindowThing.read(pid: pid, context: settling)) else { return (nil, false, nil) }
            do {
                let same = try await MacControlMemory.shared.learn(change, byPointer: press.byPointer, landed: press.landed)
                return (change, same, await MacControlMemory.shared.saidDamage())
            } catch { return (change, false, "What this control did could not be remembered: " + error.localizedDescription) }
        }
        guard let change = settled.change else { return reply }
        movement.learned(change, asBefore: settled.same)
        guard let trouble = settled.trouble else { return reply }
        var detail = reply.detail
        detail["control_memory_error"] = .string(trouble)
        return MacFourVerbsReply(ok: reply.ok, text: reply.text + "\n" + trouble, detail: detail)
    }
}
