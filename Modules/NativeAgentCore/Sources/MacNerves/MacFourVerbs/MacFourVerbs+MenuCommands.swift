import Foundation
import AppKit
import Synchronization
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MacFourVerbs+MenuCommands.swift` | `MacFourVerbs`: Menu/popup actions retain ambiguity, effect verification and read failures; `pressingMenu`: a menu command pressed on its own, held, watched and told as an act is; an app with no window is pressed the same way; `commandToPress`: a plain name the window was read not to have, that is exactly one command, by the same road, else `elsewhere` says where the menus have it |

extension MacFourVerbs {
    func menuCommandReply(
        _ target: String, verb: MacActVerb, seen before: Sighting,
        turn: Turn, context: MacOperationContext
    ) async -> MacFourVerbsReply? {
        guard Self.menuVerbs.contains(verb) else { return nil }
        let screen = before.render
        let lookup = await menuLookup(target, turn: turn, context: context)
        if let refusal = Self.menuLookupRefusal(target, lookup: lookup, screen: screen) { return refusal }
        guard let row = lookup.row, let path = Self.string(row["path"]) else {
            guard Self.isMenuPath(target), let parts = Optional(MacMenuBar.components(target)), let menu = parts.first, let command = parts.last else { return nil }
            let near = await menuLookup(command, turn: turn, context: context)
            let paths = (near.row.flatMap { Self.string($0["path"]) }.map { [$0] } ?? near.candidates + near.near)
                .filter { MacMenuBar.components($0).count == parts.count
                    && Self.normalize(MacMenuBar.components($0).first ?? "") == Self.normalize(menu) }
            guard !paths.isEmpty else { return nil }
            let wanted = Self.normalize(command)
            let named = paths.filter { Self.normalize(MacMenuBar.components($0).last ?? "").contains(wanted) }
            let shown = Array((named.isEmpty ? paths : named).prefix(8))
            return MacFourVerbsReply(ok: false,
                text: "No menu command is named \(parts.joined(separator: " › ")). Nothing was pressed. "
                    + (named.isEmpty ? "That menu has: " : "Nearest in that menu: ") + shown.joined(separator: "; ")
                    + ". Pass the one you mean.\n" + screen,
                detail: ["error": .string("menu_path_not_found"), "target": .string(target), "effects": .string("none"),
                         "candidates": .array(shown.map(JSONValue.string))])
        }
        return await pressMenu(path, screen: "\n" + screen, before: before, turn: turn, context: context)
    }

    func menuPressNoWindow(_ target: String, turn: Turn, context: MacOperationContext) async -> MacFourVerbsReply {
        let lookup = await menuLookup(target, turn: turn, context: context)
        if let refusal = Self.menuLookupRefusal(target, lookup: lookup) { return refusal }
        let path = lookup.row.flatMap { Self.string($0["path"]) } ?? target
        return await pressMenu(path, screen: "", turn: turn, context: context)
    }

    func pressMenu(_ path: String, screen: String, before: Sighting? = nil,
                   turn: Turn, context: MacOperationContext) async -> MacFourVerbsReply {
        let was = before?.pid.flatMap { MacWindowThing.read(pid: $0, context: context) }
        let pressed: MacControlResult
        do { pressed = try await host.dispatch(action: "menu_press", body: ["path": .string(path)], turn: turn,
            context: context.with(\.sightedHandWindow, before?.window)) } catch {
            return MacFourVerbsReply(ok: false, text: "Couldn't press the menu command \(path): \(error)" + screen,
                                     detail: ["error": .string("menu_press_unavailable"), "message": .string("\(error)"),
                                              "outcome_unknown": .bool(true),
                                              "menu_path": .string(path)])
        }
        let reply = await menuReceipt(pressed, path: path, app: nil,
            screen: screen, before: before, fromAct: true, turn: turn, context: context)
        guard let before else { return reply }
        return await learned(reply, command: path, before: before, was: was, context: context)
    }

    public func pressingMenu(_ path: String, app: String?, turn: Turn, context: MacOperationContext,
        press: @escaping @Sendable (MacOperationContext) async throws -> MacControlResult) async throws -> (pressed: MacControlResult, reply: MacFourVerbsReply) {
        let answer = Mutex<Result<MacControlResult, any Error>?>(nil)
        let pid = app.flatMap(Self.runningPID) ?? turn.macContinuation?.app?.processIdentifier ?? MacKeyFront.app()?.pid
        let reply = await holdingActSerial(sent: nil, turn: turn, context: context) { context in
            await self.answering(pid: pid, spare: 0, context: context) { context in
                do {
                    let pressed = try await press(context)
                    answer.withLock { $0 = .success(pressed) }
                    let target = Self.object(Self.object(pressed.output)["app"])
                    return await self.menuReceipt(pressed, path: path, app: Self.string(target["bundle_id"]) ?? Self.string(target["name"]), screen: "",
                                                  before: nil, fromAct: false, turn: turn, context: context)
                } catch {
                    answer.withLock { $0 = .failure(error) }
                    return Self.unknownActionReply(error, operation: "the menu command \(path)", app: app)
                }
            }
        } ?? .init(ok: false, text: "The action was cancelled before it started.", detail: ["error": .string("cancelled"), "effects": .string("none")])
        if let settled = answer.withLock({ $0 }) { return (pressed: try settled.get(), reply: reply) }
        return (pressed: MacControlResult(ok: false, action: "menu_press", output: .object(reply.detail), error: Self.string(reply.detail["error"]), durationMs: 0),
                reply: reply)
    }

    private func menuReceipt(_ pressed: MacControlResult, path: String, app: String?, screen: String, before: Sighting?, fromAct: Bool,
                             turn: Turn, context: MacOperationContext) async -> MacFourVerbsReply {
        if pressed.ok {
            let output = Self.object(pressed.output)
            var text = "Pressed the menu command \(path)."
            var detail = Self.operationDetail(pressed)
            let look = await sight(part: nil, app: app, turn: turn,
                context: context.with(\.observingActResult, fromAct))
            if fromAct {
                completedObservation(look, before: before, verified: Self.hasMechanicalEvidence(output), turn: turn, context: context)
            }
            switch look {
            case .seen(let after):
                guard fromAct else { text += "\n" + after.render; break }
                _ = Self.judgedBySight(&detail, saw: Self.saw(before: before, after: after))
                text += "\n" + after.render
            case .blind(let unseen):
                text += " The screen after could not be read: "
                    + (Self.string(unseen.detail["message"]) ?? unseen.text)
                detail["screen_after"] = .object(unseen.detail.filter { ["error", "remedy"].contains($0.key) }
                    .merging(["message": unseen.detail["message"] ?? .string(unseen.text)]) { $1 })
            }
            detail["menu_path"] = output["path"] ?? .string(path)
            return MacFourVerbsReply(ok: true, text: text, detail: detail)
        }
        var detail = Self.operationDetail(pressed)
        detail["error"] = detail["error"] ?? .string("menu_press_failed")
        detail["menu_path"] = .string(path)
        let why = Self.string(Self.object(pressed.output)["message"]) ?? pressed.error ?? "the app refused it"
        return MacFourVerbsReply(ok: false, text: "Couldn't press the menu command \(path): \(why)" + screen, detail: detail)
    }

    func selectInPopup(_ popup: ActTarget, option: String, before: Sighting, attention: BurstAttention?, turn: Turn,
        context: MacOperationContext) async -> MacFourVerbsReply {
        func rereadPopup(in after: Sighting) -> MacLookAffordance? {
            guard let window = before.window, let identity = window.nativeWindow, let current = after.window,
                  current.pid == window.pid, current.nativeWindow == identity, window.holds(current.document),
                  let path = popup.sourceAXPath,
                  let original = before.percept?.affordances.first(where: { $0.handle == popup.handle && $0.path == path }),
                  !original.handleAmbiguous else { return nil }
            return after.percept?.affordances.first {
                $0.path == path && $0.handle == original.handle && $0.role == original.role && !$0.handleAmbiguous
            }
        }
        func fail(_ words: String, _ error: String, screen: String) -> MacFourVerbsReply {
            MacFourVerbsReply(ok: false, text: words + "\n" + screen,
                              detail: ["error": .string(error), "verb": .string("select"), "target": .string(option)])
        }
        var body: [String: JSONValue] = [
            "verb": .string("click"), "handle": .string(popup.handle), "frame_id": .string(before.frameId),
        ]
        Self.addAttention(attention, to: &body)
        let opened: MacControlResult
        do { opened = try await host.dispatch(action: "act", body: body, turn: turn, context: context) } catch {
            let unknown = Self.unknownActionReply(error, operation: "opening \(Self.name(popup))", app: before.appName)
            return MacFourVerbsReply(ok: false, text: unknown.text + "\nThe option click was never sent.\n" + before.render,
                detail: unknown.detail.merging(["verb": .string("select"), "target": .string(option)]) { current, _ in current })
        }
        guard opened.ok else {
            let refusal = fail("Couldn't open \(Self.name(popup)): "
                + (Self.string(Self.object(opened.output)["message"]) ?? opened.error ?? "the Mac refused the click") + ".",
                "popup_not_opened", screen: before.render)
            return MacFourVerbsReply(ok: false, text: refusal.text,
                                     detail: refusal.detail.merging(Self.operationDetail(opened)) { current, _ in current })
        }
        func afterOpening(_ reply: MacFourVerbsReply, cleanup: MacFourVerbsReply? = nil) -> MacFourVerbsReply {
            var detail = reply.detail, text = reply.text
            var delivery = InputDelivery()
            delivery.add(Self.object(opened.output))
            delivery.add(reply.detail)
            if let cleanup {
                delivery.add(cleanup.detail)
                if !cleanup.ok { text += " Cleanup: " + cleanup.text }
                detail["popup_cleanup"] = .object(cleanup.detail)
            }
            delivery.publish(into: &detail)
            if !reply.ok {
                detail["effects_may_have_occurred"] = .bool(true)
                if detail["effects"] == .string("none") { detail["effects"] = .string("partial") }
            }
            return .init(ok: reply.ok, text: text, detail: detail)
        }
        let open: Sighting
        switch await sight(part: nil, turn: turn, context: context) {
        case .seen(let hit): open = hit
        case .blind(let reply):
            let unseen = fail("Clicked \(Self.name(popup)) but couldn't see whether it opened. " + reply.text,
                              "popup_unobserved", screen: "")
            return afterOpening(.init(ok: false, text: unseen.text,
                detail: reply.detail.merging(["status": .string("acted_unobserved")]) { _, new in new }))
        }
        guard let pid = open.pid, pid == before.pid else {
            return afterOpening(fail("The popup's app changed during observation; no selection or cleanup key was sent.",
                "popup_owner_changed", screen: open.render))
        }
        let items = open.targets.filter { $0.kind == "menu item" }
        guard case .hit(let item) = Self.resolve(option, among: items), Self.answers(option, item, exact: true), item.enabled == true else {
            var cleanup: [String: JSONValue] = ["gesture": .string("key"), "keys": .string("escape"),
                                               "require_frame_id": .string(open.frameId)]
            Self.addAttention(attention, to: &cleanup)
            let dismissed = await performHand(body: cleanup, description: "Sent Escape to the observed popup.",
                attention: attention, before: open, confirm: false, turn: turn, context: context)
            let offered = items.compactMap { $0.enabled == true ? $0.label : nil }.filter { !$0.isEmpty }
            let words = "\(Self.name(popup)) has no \"\(option)\" to choose"
                + (offered.isEmpty ? "." : "; it offers: " + offered.joined(separator: ", ") + ".")
            switch await sight(part: nil, turn: turn, context: context) {
            case .blind(let reply):
                return afterOpening(fail(words + " I couldn't confirm that the popup closed. " + reply.text,
                            "popup_dismissal_unverified", screen: ""), cleanup: dismissed)
            case .seen(let after):
                let closed = dismissed.ok && after.pid == open.pid && after.percept?.truncated == false
                    && !after.targets.contains { $0.kind == "menu item" }
                    && rereadPopup(in: after) != nil
                return afterOpening(fail(
                    words + (closed ? " The popup is closed; I didn't select an option."
                                    : " I couldn't confirm that the popup closed; I didn't select an option."),
                    closed ? "option_not_offered" : "popup_dismissal_unverified", screen: after.render
                ), cleanup: dismissed)
            }
        }
        let carry = SightCarry()
        let pickedContext = context.with(\.actSight, carry).with(\.defersActPicture, true)
        let picked = await performSupplementalSemantic(
            .click, direction: .down, candidate: item, target: option, text: nil, holding: nil,
            attention: attention, before: open
        , turn: turn, context: pickedContext)
        let after = carry.last
        guard picked.ok else {
            if Self.inputLeftTheHand(picked) {
                completedObservation(after.map(Sighted.seen), before: before, verified: Self.hasMechanicalEvidence(picked.detail),
                    turn: turn, context: context)
            }
            return afterOpening(picked)
        }
        let value: String?
        let screen: String
        if let after {
            value = rereadPopup(in: after)?.toJSON().objectValue?["value"]?.stringValue
            screen = after.render
        } else {
            value = nil
            screen = "The selection's resulting screen was unavailable."
        }
        let wanted = item.label ?? option
        let verdict = MacActClosedLoop.verify(.state(wanted), value: value)
        completedObservation(after.map(Sighted.seen), before: before, verified: Self.hasMechanicalEvidence(verdict.receipt),
            turn: turn, context: context)
        var detail = picked.detail.merging(verdict.receipt) { _, new in new }
        detail["verb"] = .string("select")
        detail["target"] = .string(option)
        detail["matched"] = .string(wanted)
        if let after {
            if Self.judgedBySight(&detail, saw: Self.saw(before: before, after: after)) {
                return afterOpening(.init(ok: true, text: "Selected \"\(wanted)\" in \(Self.name(popup)).\n" + screen, detail: detail))
            }
        }
        let words = verdict.status == "acted" ? "Chose \"\(wanted)\" in \(Self.name(popup))."
            : "Sent the selection of \"\(wanted)\". The original popup did not confirm the selection."
        return afterOpening(.init(ok: verdict.status != "acted_mismatch",
            text: words + (verdict.status == "acted_mismatch" ? verdict.note.map { " " + $0 } ?? "" : "") + "\n" + screen, detail: detail))
    }

    struct MenuLookup {
        let row: [String: JSONValue]?
        var candidates: [String] = []
        var ambiguous: Bool = false
        var near: [String] = []
        var failure: MacFourVerbsReply?
        var command: String?
        var offers: [Offer] = []
    }

    static let menuVerbs: Set<MacActVerb> = [.click, .open, .select, .toggle]

    func menuCommands(_ once: ActOnce, turn: Turn, context: MacOperationContext) async -> MenuLookup {
        guard once.menus, Self.menuVerbs.contains(once.verb) else { return MenuLookup(row: nil) }
        return await menuLookup(once.target, turn: turn, context: context)
    }

    static func commandToPress(_ once: ActOnce, in sighting: Sighting, context: MacOperationContext) -> String? {
        guard once.remembered.isEmpty, once.firstSighted == nil, once.bareFields.isEmpty, once.holding == nil, [nil, "left"].contains(once.button),
              (once.text ?? "").isEmpty, namesControl(once.target), context.nativeSurfaceApp == nil, showsAbsence(of: once.target, sighting) else { return nil }
        return once.commands?.command
    }

    private static func showsAbsence(of target: String, _ sighting: Sighting) -> Bool {
        guard let percept = sighting.percept, let window = sighting.window, percept.modal == nil, !isThin(sighting),
              ![window.role, window.subrole].contains(where: { $0.map(MacPerceptionCompiler.modalSubroles.contains) == true }) else { return false }
        let seam = object(sighting.detail["seam"])
        if seam["seek"] == .string(target), seam["seek_found"] == .bool(false) { return true }
        return seam["seek_found"] != .bool(true) && !percept.truncated && percept.affordancesOmitted == 0
    }

    private static func command(named said: String, among hits: [[String: JSONValue]], of count: Int64?) -> String? {
        guard count == Int64(hits.count), !hits.contains(where: { $0["opens_submenu"] == .bool(true) }) else { return nil }
        let enabled = hits.filter { $0["enabled"] == .bool(true) }
        guard let row = hits.count == 1 ? hits.first : enabled.count == 1 ? enabled.first : nil, let path = string(row["path"]), isMenuPath(path),
              let title = MacMenuBar.components(MacMenuBar.selection(path).path).last, MacMenuBar.normalized(title) == MacMenuBar.normalized(said)
        else { return nil }
        return path
    }

    static func menuLookupRefusal(_ target: String, lookup: MenuLookup, screen: String? = nil) -> MacFourVerbsReply? {
        if lookup.row == nil, isMenuPath(target), let failure = lookup.failure {
            let unpressed = failure.text.localizedCaseInsensitiveContains("nothing was pressed") ? "" : " Nothing was pressed."
            return MacFourVerbsReply(ok: false, text: failure.text + unpressed + (screen.map { "\n" + $0 } ?? ""),
                                     detail: failure.detail)
        }
        guard lookup.ambiguous else { return nil }
        return MacFourVerbsReply(
            ok: false,
            text: "More than one menu command matches \"\(target)\""
                + (lookup.candidates.isEmpty ? "." : ": " + lookup.candidates.joined(separator: "; ") + ".")
                + """
                     Use a displayed path including its [first]/[second] suffix when shown, or the command's key chord. No command was pressed.
                    """ + (screen.map { "\n" + $0 } ?? ""),
            detail: ["error": .string("menu_path_ambiguous"),
                     "target": .string(target), "candidates": .array(lookup.candidates.map(JSONValue.string))]
        )
    }

    struct MenuHint {
        var text: String = ""
        var detail: [String: JSONValue] = [:]
    }

    static func elsewhere(_ once: ActOnce, includingWays: Bool = true) -> MenuHint {
        let hint = once.commands.map(menuHint) ?? MenuHint()
        var words = once.remembered
        if includingWays, let ways = once.ways {
            let nearby = nearest(to: offerWords(once.target), among: [], ways: ways)
            if !nearby.isEmpty { words += " I also remember " + nearby.joined(separator: " · ") + "." }
        }
        return MenuHint(text: words + hint.text, detail: hint.detail)
    }

    private static func menuHint(_ lookup: MenuLookup) -> MenuHint {
        let paths = lookup.row.flatMap { Self.string($0["path"]) }.map { [$0] } ?? lookup.candidates
        guard !paths.isEmpty else {
            guard let failure = lookup.failure else { return MenuHint() }
            return MenuHint(text: " " + failure.text,
                            detail: ["menu_lookup_failure": .object(failure.detail)])
        }
        if paths.count == 1, !MacMenuBar.isPath(paths[0]) || lookup.row?["opens_submenu"] == .bool(true) {
            return MenuHint(text: " \(paths[0]) is a menu in the menu bar; press a command in it by its path, such as \"\(paths[0]) > …\"; "
                + "mac.menu lists its commands.")
        }
        return MenuHint(text: " The menus have it at " + paths.joined(separator: "; ")
            + (paths.count == 1 ? "; pass that path." : "; pass the path you mean."))
    }

    func menuLookup(_ target: String, turn: Turn, context: MacOperationContext) async -> MenuLookup {
        let said = target.trimmingCharacters(in: .whitespacesAndNewlines)
        let roleName = MacMenuBar.isPath(said) ? nil : Self.stripRoleWords(said)
        var body: [String: JSONValue] = ["find": .string(said)]
        if let roleName, roleName != Self.normalize(said), !roleName.isEmpty { body["role_name"] = .string(roleName) }
        let found: MacControlResult
        do { found = try await host.dispatch(action: "menu", body: body, turn: turn, context: context) } catch {
            return MenuLookup(row: nil, failure: Self.unknownActionReply(error, operation: "reading the menus", app: nil, readOnly: true))
        }
        let output = Self.object(found.output)
        guard found.ok else {
            let reason = Self.string(output["message"]) ?? found.error ?? "the Mac refused the read"
            return MenuLookup(row: nil, failure: MacFourVerbsReply(ok: false,
                text: "I couldn't read the menus: " + reason + (reason.hasSuffix(".") ? "" : "."),
                detail: Self.operationDetail(found)))
        }
        let hits = Self.array(output["found"]).map(Self.object)
        let command = output["incomplete"] == .bool(true) ? nil : Self.command(named: said, among: hits, of: Self.int(output["found_count"]))
        let rows = Self.array(output["paths"]).map(Self.object)
        let offers = rows.compactMap { row -> Offer? in
            guard row["opens_submenu"] != .bool(true), let path = Self.string(row["path"]), Self.isMenuPath(path) else { return nil }
            return Offer(said: path + (row["enabled"] == .bool(false) ? " (menu, greyed out)" : " (menu)"),
                         words: MacMenuBar.components(path).map(Self.normalize).joined(separator: " "))
        }
        if hits.count > 1 {
            return MenuLookup(row: nil, candidates: hits.compactMap { row in
                Self.string(row["path"]).map { path in
                    path + (Self.string(row["chord"]).map { " (key: \($0))" } ?? "")
                }
            }, ambiguous: true, command: command, offers: offers)
        }
        return MenuLookup(row: hits.first, near: hits.isEmpty ? rows.compactMap { Self.string($0["path"]) } : [], command: command, offers: offers)
    }

    static func isMenuPath(_ target: String) -> Bool {
        MacMenuBar.isPath(target) && MacMenuBar.components(target).count > 1
    }
}
