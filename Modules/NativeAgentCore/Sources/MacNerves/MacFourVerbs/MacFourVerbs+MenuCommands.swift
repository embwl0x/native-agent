import Foundation
import AppKit
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MacFourVerbs+MenuCommands.swift` | `MacFourVerbs`: Menu/popup actions retain ambiguity, effect verification and read failures; with no window, a menu path goes to the app that owns the menu bar |

extension MacFourVerbs {
    func menuCommandReply(
        _ target: String, verb: MacActVerb, app: String?, seen before: Sighting,
        turn: Turn, context: MacOperationContext
    ) async -> MacFourVerbsReply? {
        guard [.click, .open, .select, .toggle].contains(verb) else { return nil }
        let screen = before.render
        if app == nil, before.pid == nil {
            return MacFourVerbsReply(ok: false, text: "I can't identify the front app's process, so nothing was pressed.",
                detail: ["error": .string("front_unknown")])
        }
        let lookup = await menuLookup(target, app: app ?? before.appName, frontPid: app == nil ? before.pid : nil, turn: turn, context: context)
        if let refusal = Self.menuLookupRefusal(target, lookup: lookup, screen: screen) { return refusal }
        guard let row = lookup.row, let path = Self.string(row["path"]) else {
            guard Self.isMenuPath(target), let parts = Optional(MacMenuBar.components(target)), let menu = parts.first, let command = parts.last else { return nil }
            let near = await menuLookup(command, app: app ?? before.appName, frontPid: app == nil ? before.pid : nil, turn: turn, context: context)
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
        if app == nil, let pid = before.pid {
            return await pressMenu(path, ["path": .string(path), "require_front": .bool(true),
                                          "require_front_pid": .int(Int64(pid))], screen: "\n" + screen, before: before, turn: turn, context: context)
        }
        guard let app else { return nil }
        return await pressMenu(path, ["path": .string(path), "app": .string(app)],
                               screen: "\n" + screen, before: before, turn: turn, context: context)
    }

    func menuPressNoWindow(_ target: String, app: String?, sighted: MacFourVerbsReply, expectedFrontPid: Int32?, turn: Turn,
                           context: MacOperationContext) async -> MacFourVerbsReply {
        let frontPid: Int32?
        if app == nil {
            guard let pid = NSWorkspace.shared.menuBarOwningApplication?.processIdentifier, pid > 0 else {
                return .init(ok: false, text: "I can't identify the front app's process, so nothing was pressed.",
                             detail: ["error": .string("front_unknown"), "effects": .string("none")])
            }
            guard expectedFrontPid == nil || expectedFrontPid == pid else {
                return .init(ok: false, text: "The user changed apps; nothing was pressed.",
                             detail: ["error": .string("owner_changed_apps"), "effects": .string("none")])
            }
            frontPid = pid
        } else {
            frontPid = nil
        }
        let lookup = await menuLookup(target, app: app, frontPid: frontPid, turn: turn, context: context)
        if let refusal = Self.menuLookupRefusal(target, lookup: lookup) { return refusal }
        let path = lookup.row.flatMap { Self.string($0["path"]) } ?? target
        var body: [String: JSONValue] = ["path": .string(path)]
        if let app { body["app"] = .string(app) }
        if let frontPid {
            body["require_front"] = .bool(true)
            body["require_front_pid"] = .int(Int64(frontPid))
        }
        return await pressMenu(path, body, screen: "", turn: turn, context: context)
    }

    func pressMenu(_ path: String, _ body: [String: JSONValue], screen: String, before: Sighting? = nil,
                   turn: Turn, context: MacOperationContext) async -> MacFourVerbsReply {
        let pressed: MacControlResult
        do { pressed = try await host.dispatch(action: "menu_press", body: body, turn: turn, context: context) } catch {
            return MacFourVerbsReply(ok: false, text: "Couldn't press the menu command \(path): \(error)" + screen,
                                     detail: ["error": .string("menu_press_unavailable"), "message": .string("\(error)"),
                                              "outcome_unknown": .bool(true),
                                              "menu_path": .string(path)])
        }
        return await menuReceipt(pressed, path: path, app: Self.string(body["app"]),
            screen: screen, before: before, fromAct: true, turn: turn, context: context)
    }

    public func pressedMenu(_ pressed: MacControlResult, path: String, app: String?, screen: String, turn: Turn,
        context: MacOperationContext) async -> MacFourVerbsReply {
        await menuReceipt(pressed, path: path, app: app, screen: screen, before: nil, fromAct: false, turn: turn, context: context)
    }

    static func unconfirmedMenuPress(_ paths: String) -> String {
        "Pressed \(paths). The effect is unconfirmed. Check the document or use mac.look to inspect the window before pressing again."
    }

    private func menuReceipt(_ pressed: MacControlResult, path: String, app: String?, screen: String, before: Sighting?, fromAct: Bool,
                             turn: Turn, context: MacOperationContext) async -> MacFourVerbsReply {
        if pressed.error == "front_changed" {
            return MacFourVerbsReply(ok: false, text: "The user changed apps; nothing pressed.",
                detail: Self.operationDetail(pressed).merging(["error": .string("owner_changed_apps"), "menu_path": .string(path)]) { _, new in new })
        }
        if pressed.ok {
            let output = Self.object(pressed.output)
            var text = "Pressed the menu command \(path). " + (Self.string(output["status_note"]) ?? "")
            var detail = Self.operationDetail(pressed)
            if detail["verification"] == .string("unverified"), let message = Self.string(detail["message"]) {
                text = message
                detail["menu_path"] = output["path"]
            }
            let look = await sight(part: nil, app: app, turn: turn,
                context: context.with(\.observingActResult, fromAct))
            if fromAct {
                completedObservation(look, before: before, verified: Self.hasMechanicalEvidence(output), turn: turn, context: context)
            }
            switch look {
            case .seen(let after):
                guard fromAct else { text += "\n" + after.render; break }
                let saw = Self.saw(before: before, after: after)
                if Self.judgedBySight(&detail, saw: saw).acted {
                    text = "Pressed the menu command \(path)."
                    detail["message"] = nil
                }
                text = text.trimmingCharacters(in: .whitespaces) + " " + Self.sawWords(saw, after: after) + "\n" + after.render
            case .blind(let unseen):
                text = text.trimmingCharacters(in: .whitespaces) + " The screen after could not be read: "
                    + (Self.string(unseen.detail["message"]) ?? unseen.text)
                detail["screen_after"] = .object(unseen.detail.filter { ["error", "remedy"].contains($0.key) }
                    .merging(["message": unseen.detail["message"] ?? .string(unseen.text)]) { $1 })
            }
            detail["menu_path"] = detail["menu_path"] ?? .string(path)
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
                  current.pid == window.pid, current.nativeWindow == identity, current.document == window.document,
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
        func afterOpening(_ reply: MacFourVerbsReply) -> MacFourVerbsReply {
            var detail = reply.detail
            detail["effects_may_have_occurred"] = .bool(true)
            if detail["effects"] == .string("none") { detail["effects"] = .string("partial") }
            return .init(ok: false, text: reply.text, detail: detail)
        }
        let open: Sighting
        switch await sight(part: nil, turn: turn, context: context) {
        case .seen(let hit): open = hit
        case .blind(let reply):
            let unseen = fail("Clicked \(Self.name(popup)) but couldn't see whether it opened. " + reply.text,
                              "popup_unobserved", screen: "")
            return MacFourVerbsReply(ok: false, text: unseen.text,
                                     detail: reply.detail.merging(["status": .string("acted_unobserved")]) { _, new in new })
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
            let dismissed = await context.holding(\.requiredFrontPid, open.pid) {
                context in await performHand(body: cleanup, description: "Sent Escape to the observed popup.",
                    attention: attention, before: open, confirm: false, turn: turn, context: context)
            }
            func cleanupResult(_ reply: MacFourVerbsReply) -> MacFourVerbsReply {
                afterOpening(MacFourVerbsReply(ok: reply.ok, text: reply.text + (dismissed.ok ? "" : " Cleanup: " + dismissed.text),
                    detail: reply.detail.merging(["popup_cleanup": .object(dismissed.detail)]) { _, new in new }))
            }
            let offered = items.compactMap { $0.enabled == true ? $0.label : nil }.filter { !$0.isEmpty }
            let words = "\(Self.name(popup)) has no \"\(option)\" to choose"
                + (offered.isEmpty ? "." : "; it offers: " + offered.joined(separator: ", ") + ".")
            switch await sight(part: nil, turn: turn, context: context) {
            case .blind(let reply):
                return cleanupResult(fail(words + " I couldn't confirm that the popup closed. " + reply.text,
                            "popup_dismissal_unverified", screen: ""))
            case .seen(let after):
                let closed = dismissed.ok && after.pid == open.pid && after.percept?.truncated == false
                    && !after.targets.contains { $0.kind == "menu item" }
                    && rereadPopup(in: after) != nil
                return cleanupResult(fail(
                    words + (closed ? " The popup is closed; I didn't select an option."
                                    : " I couldn't confirm that the popup closed; I didn't select an option."),
                    closed ? "option_not_offered" : "popup_dismissal_unverified", screen: after.render
                ))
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
            let saw = Self.saw(before: before, after: after)
            if Self.judgedBySight(&detail, saw: saw).acted {
                return MacFourVerbsReply(ok: true, text: "Selected \"\(wanted)\" in \(Self.name(popup)). "
                    + Self.sawWords(saw, after: after) + "\n" + screen, detail: detail)
            }
        }
        let words = verdict.status == "acted" ? "Chose \"\(wanted)\" in \(Self.name(popup))."
            : "Sent the selection of \"\(wanted)\". The original popup did not confirm the selection."
        return MacFourVerbsReply(ok: verdict.status != "acted_mismatch",
            text: words + " " + (verdict.note ?? "") + "\n" + screen, detail: detail)
    }

    struct MenuLookup {
        let row: [String: JSONValue]?
        var candidates: [String] = []
        var ambiguous: Bool = false
        var near: [String] = []
        var failure: MacFourVerbsReply?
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

    func menuHint(_ target: String, verb: MacActVerb, app: String?, turn: Turn, context: MacOperationContext) async -> MenuHint {
        guard [.click, .open, .select, .toggle].contains(verb) else { return MenuHint() }
        let lookup = await menuLookup(target, app: app, turn: turn, context: context)
        let paths = lookup.row.flatMap { Self.string($0["path"]) }.map { [$0] } ?? lookup.candidates
        guard !paths.isEmpty else {
            guard let failure = lookup.failure else { return MenuHint() }
            return MenuHint(text: " " + failure.text,
                            detail: ["menu_lookup_failure": .object(failure.detail)])
        }
        if paths.count == 1, !MacMenuBar.isPath(paths[0]) {
            return MenuHint(text: " \(paths[0]) is a menu in the menu bar; press a command in it by its path, such as \"\(paths[0]) > …\"; "
                + "mac.menu lists its commands.")
        }
        return MenuHint(text: " The menus have it at " + paths.joined(separator: "; ")
            + (paths.count == 1 ? "; pass that path." : "; pass the path you mean."))
    }

    func menuLookup(_ target: String, app: String?, frontPid: Int32? = nil, turn: Turn, context: MacOperationContext) async -> MenuLookup {
        let said = target.trimmingCharacters(in: .whitespacesAndNewlines)
        let roleName = MacMenuBar.isPath(said) ? nil : Self.stripRoleWords(said)
        var body: [String: JSONValue] = ["find": .string(said)]
        if let roleName, roleName != Self.normalize(said), !roleName.isEmpty { body["role_name"] = .string(roleName) }
        if let app { body["app"] = .string(app) }
        if let frontPid { body["require_front_pid"] = .int(Int64(frontPid)) }
        let found: MacControlResult
        do { found = try await host.dispatch(action: "menu", body: body, turn: turn, context: context) } catch {
            return MenuLookup(row: nil, failure: Self.unknownActionReply(error, operation: "reading the menus", app: app, readOnly: true))
        }
        let output = Self.object(found.output)
        guard found.ok else {
            let reason = Self.string(output["message"]) ?? found.error ?? "the Mac refused the read"
            return MenuLookup(row: nil, failure: MacFourVerbsReply(ok: false,
                text: "I couldn't read the menus: " + reason + (reason.hasSuffix(".") ? "" : "."),
                detail: Self.operationDetail(found)))
        }
        let hits = Self.array(output["found"]).map(Self.object)
        if hits.count > 1 {
            return MenuLookup(row: nil, candidates: hits.compactMap { row in
                Self.string(row["path"]).map { path in
                    path + (Self.string(row["chord"]).map { " (key: \($0))" } ?? "")
                }
            }, ambiguous: true)
        }
        return MenuLookup(row: hits.first, near: hits.isEmpty ? Self.array(output["paths"]).compactMap { Self.string(Self.object($0)["path"]) } : [])
    }

    static func isMenuPath(_ target: String) -> Bool {
        MacMenuBar.isPath(target) && MacMenuBar.components(target).count > 1
    }
}
