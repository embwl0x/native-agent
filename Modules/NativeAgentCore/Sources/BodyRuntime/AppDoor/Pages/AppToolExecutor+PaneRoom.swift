import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AppToolExecutor+PaneRoom.swift` | The room pane.room reads and pane.show and pane.hide answer with: the pane's own window frame as applied, each display's visible frame, the HUD's panes, every pane window of the agent's and the frontmost app's windows (name and frame), as fields and one plain paragraph, and the rule for place, x, y, width and height; hud.set: the HUD chat and layout lock through the window, and the standing choices saved in the preferences with no window needed: the panes' until (`pane_until`, turn or closed) and the HUD's glass (`glass`, a `GlassLook` or default), hud.set saying the glass as saved and pane.room as the window resolved it (whether Reduce Transparency draws it solid included), with its measured contrasts; a show's answer saying whether its height settled to the revision it showed, or why not; a show's answer saying the window's one presentation of the pane (`presentation`) and a room's saying each pane this conversation holds (`presentations`), in the window's words, from the presentation it has mounted, never a guess from the mode; a glass argument read once (`glass`); pane.room also says which panes kept until closed did not come back, and this conversation's closed panes a show brings back |

extension AppToolExecutor {
    static var frameRule: String {
        let span = { (range: ClosedRange<Double>) in ConversationPanes.amount(range.lowerBound) + " to " + ConversationPanes.amount(range.upperBound) }
        return "place is one of " + PaneRoom.places.joined(separator: ", ") + ", on the display the pane is on; x and y put the pane's "
            + "top-left corner in points from the main display's top-left, y down (" + span(PaneRoom.positions) + ", any display); width is "
            + span(PaneRoom.widths) + " and height " + span(PaneRoom.heights) + " points. x or y beside place moves only that axis, and the "
            + "window fits all of them to the visible frame of the display it lands on."
    }

    @MainActor
    func runPaneRoom(input: [String: JSONValue], turn: Turn) async -> JSONValue {
        let engine = NativeAgentEngine.forRoot(quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot())
        let given = JSONValue.trimmedStringOrEmpty(input["__session_id"])
        let session = given.isEmpty ? turn.session ?? "" : given
        var fields: [String: JSONValue] = ["target": .string("pane"), "verb": .string("room")]
        let held = await engine.panes.panes(in: session).map(\.id)
        let ask = PaneRoom.Ask(session: session, id: "", turn: turn.id, close: false, place: nil, x: nil, y: nil, width: nil, height: nil,
                               panes: held)
        guard await engine.faceActs.hasRenderer, case .paneRoom(let room)? = try? await engine.faceActs.call(.framePane(ask)) else {
            fields["effects"] = .string("none")
            return Self.interactionFailure("no_window", "No window process answered, so the room could not be read.", extra: fields)
        }
        var words = Self.roomAnswer(room, ask: ask, fields: &fields)
        let shown = (room.presentations ?? []).filter { held.contains($0.pane) }
        if !shown.isEmpty {
            fields["presentations"] = .object(Dictionary(shown.map { ($0.pane, JSONValue.string($0.state)) }) { _, new in new })
            words += "\nYour panes in this conversation, as the window presents them: "
                + shown.map { $0.pane + ": " + $0.words }.joined(separator: " ")
        }
        words += Self.hudGlassWords(fields: &fields, drawn: room)
        let notes = await engine.panes.restoreNotes
        if !notes.isEmpty {
            fields["restore_notes"] = .array(notes.map(JSONValue.string))
            words += "\nWhen panes kept until closed came back: " + notes.joined(separator: " ")
        }
        let closed = await engine.panes.closedPanes(in: session)
        if !closed.isEmpty {
            fields["closed"] = .array(closed.map { JSONValue.object(["id": .string($0.id), "title": $0.title.map(JSONValue.string) ?? .null]) })
            words += "\n" + ConversationPanes.returnable(closed)
        }
        fields["status"] = .string("ok")
        fields["detail"] = .string(words.trimmingCharacters(in: .whitespacesAndNewlines))
        return .object(fields)
    }

    static func glass(_ value: JSONValue?) throws -> GlassLook?? {
        guard let value, value != .null else { return .none }
        if value.stringValue == GlassLook.standardWord { return .some(nil) }
        guard let fields = value.objectValue, Set(fields.keys).isSubset(of: ["tint", "clearness"]) else {
            throw PartCallError(code: "bad_glass", message: GlassLook.teaching)
        }
        let tint = fields["tint"].flatMap { $0 == .null ? nil : $0 }
        let clearness = fields["clearness"].flatMap { $0 == .null ? nil : $0 }
        guard tint == nil || tint?.stringValue != nil, clearness == nil || clearness?.finiteDoubleValue != nil else {
            throw PartCallError(code: "bad_glass", message: GlassLook.teaching)
        }
        let look = GlassLook(tint: tint?.stringValue?.trimmingCharacters(in: .whitespaces), clearness: clearness?.finiteDoubleValue)
        if let refusal = GlassLook.refusal(tint: look.tint, clearness: look.clearness) {
            throw PartCallError(code: "bad_glass", message: refusal)
        }
        return .some(look.isEmpty ? nil : look)
    }

    static func glassField(_ look: GlassLook?, solid: Bool = false, source: String? = nil) -> JSONValue {
        let drawn = (look ?? GlassLook()).drawn
        let tenth = { (value: Double) in JSONValue.double((value * 10).rounded(.down) / 10) }
        var asked: [String: JSONValue] = [:]
        if let tint = look?.tint { asked["tint"] = .string(tint) }
        if let clearness = look?.clearness { asked["clearness"] = .double(clearness) }
        return .object(["asked": look == nil ? .string(GlassLook.standardWord) : .object(asked),
                        "drawn": .object(["tint": .string(drawn.hex), "clearness": .double((drawn.clearness * 100).rounded() / 100),
                                          "contrast": tenth(drawn.primary), "secondary_contrast": tenth(drawn.secondary),
                                          "edge": .double((drawn.edge * 100).rounded() / 100),
                                          "edged_contrast": tenth(drawn.edgedPrimary), "edged_secondary_contrast": tenth(drawn.edgedSecondary),
                                          "edge_carries": .bool(drawn.edgeCarries), "solid": .bool(solid),
                                          "solid_contrast": tenth(drawn.solidPrimary)]),
                        "source": source.map(JSONValue.string) ?? .null])
    }

    static func hudGlassWords(fields: inout [String: JSONValue], drawn room: PaneRoom? = nil) -> String {
        guard let room else {
            let look = GlassLook.standing
            fields["glass"] = glassField(look, source: "saved")
            return "\nThe HUD's glass as saved (each window draws it once it reads the change): " + GlassLook.said(look) + "."
        }
        fields["glass"] = glassField(room.glass, solid: room.solid == true, source: "window")
        return "\nThe HUD's glass as the window draws it: " + GlassLook.said(room.glass, solid: room.solid == true) + "."
    }

    @MainActor
    func runHUDSet(input: [String: JSONValue]) async throws -> JSONValue {
        let chat = input["chat"]?.stringValue
        let locked = input["locked"]?.boolValue
        let until = input["pane_until"]?.stringValue
        let glass: GlassLook??
        do { glass = try Self.glass(input["glass"]) } catch {
            let refused = ConversationPanes.refusal(error).failure
            return ChatToolOutcome.refusedBeforeRunning(code: refused.code, detail: refused.message + " Nothing changed.",
                                                        extra: ["argument_path": .string("args.glass")])
        }
        guard chat != nil || locked != nil || until != nil || glass != nil else {
            return ChatToolOutcome.refusedBeforeRunning(code: "hud_setting_required",
                detail: "Pass chat (folded or open), locked (true or false), pane_until (turn or closed), glass, or any of them.")
        }
        let engine = NativeAgentEngine.forRoot(quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot())
        if chat == nil, locked == nil {
            return await Self.setStanding(until: until, glass: glass, engine: engine, changed: false, fields: [:], words: "")
        }
        guard await engine.faceActs.hasRenderer else {
            return ChatToolOutcome.refusedBeforeRunning(code: "no_window",
                detail: "No window process is connected. Open NativeAgent's window to set the HUD.")
        }
        let reply: FaceReply
        do {
            reply = try await engine.faceActs.call(.setHUD(chatFolded: chat.map { $0 == "folded" }, locked: locked))
        } catch is CancellationError { throw CancellationError() }
        catch let failure as WireFailure where failure.code == "renderer_unavailable" {
            return ChatToolOutcome.refusedBeforeRunning(code: "no_window", detail: failure.message)
        } catch {
            return Self.failure("hud_unconfirmed", "The window did not confirm the HUD change. \(error.localizedDescription)",
                                extra: ["effects": .string("unknown")])
        }
        switch reply {
        case .hudState(let chatFolded, let locked, let changed, let room):
            let chat = chatFolded ? "folded" : "open"
            var fields: [String: JSONValue] = ["status": .string("ok"), "chat": .string(chat), "locked": .bool(locked),
                                                "changed": .bool(changed), "effects": .string(changed ? "occurred" : "none")]
            let roomWords = Self.roomAnswer(room, fields: &fields)
            let words = "HUD chat is \(chat) and the layout is \(locked ? "locked" : "unlocked")."
            return await Self.setStanding(until: until, glass: glass, engine: engine, changed: changed, fields: fields, words: words + roomWords)
        case .refused(let failure), .failed(let failure):
            var fields = failure.fields?.mapValues(JSONValue.string) ?? [:]
            let detail = [failure.message, failure.cause].compactMap { $0 }.joined(separator: " ")
            if case .refused = reply, failure.effects == .none {
                return ChatToolOutcome.refusedBeforeRunning(code: failure.code, detail: detail, extra: fields)
            }
            fields["effects"] = .string(failure.effects == .known ? "occurred" : failure.effects.rawValue)
            return Self.failure(failure.code, detail, extra: fields)
        case .cancelled:
            throw CancellationError()
        default:
            return Self.failure("hud_unconfirmed", "The window did not return the HUD state.",
                                extra: ["effects": .string("unknown")])
        }
    }

    private static func setStanding(until: String?, glass: GlassLook??, engine: NativeAgentEngine, changed: Bool,
                                    fields: [String: JSONValue], words: String) async -> JSONValue {
        var fields = fields
        var said = words
        var moved = false
        if let until {
            moved = ConversationPanes.standingUntil != until
            do { try await engine.settingsFeed.setPreference(.string(until), key: ConversationPanes.untilKey) }
            catch {
                fields["effects"] = .string(changed ? "occurred" : "none")
                return Self.failure("pane_until_unsaved", (said.isEmpty ? "" : said + "\n")
                    + "The panes' standing until was not saved: \(error.localizedDescription)", extra: fields)
            }
            fields["pane_until"] = .string(until)
            said += (said.isEmpty ? "" : "\n") + (until == "turn"
                ? "A pane shown with no until now leaves the HUD when the turn that showed it ends, unless the user has hold of it."
                : "A pane shown with no until now stays until it is closed.") + " An explicit until wins. A re-show keeps closed or turn. A deadline lasts one showing."
        }
        if let glass {
            let shifts = GlassLook.standing != glass
            do { try await engine.settingsFeed.setPreference(glass.map { PartFace.Value.string($0.stored) } ?? PartFace.Value.null, key: GlassLook.key) }
            catch {
                fields["effects"] = .string(changed || moved ? "occurred" : "none")
                return Self.failure("glass_unsaved", (said.isEmpty ? "" : said + "\n")
                    + "The HUD's glass was not saved: \(error.localizedDescription)", extra: fields)
            }
            moved = moved || shifts
        }
        said += hudGlassWords(fields: &fields)
        if glass != nil { said += " Every HUD surface follows it; a pane's own glass (pane.show glass) is drawn over it, field by field." }
        fields["status"] = .string("ok")
        fields["changed"] = .bool(changed || moved)
        fields["effects"] = .string(changed || moved ? "occurred" : "none")
        fields["detail"] = .string(said.trimmingCharacters(in: .whitespacesAndNewlines))
        return .object(fields)
    }

    static func roomAnswer(_ room: PaneRoom, ask: PaneRoom.Ask? = nil, fields: inout [String: JSONValue]) -> String {
        let spot = { (one: PaneRoom.Spot) in Self.spot(one, in: room) }
        let said = { (one: PaneRoom.Spot) in Self.said(one, in: room) }
        fields["room"] = .object(["surface": .string(room.surface), "displays": .array(room.displays.map(spot)),
                                  "hud": .array(room.hud.map(spot)), "panes": .array(room.panes.map(spot)),
                                  "front": room.front.map { JSONValue.array($0.map(spot)) } ?? .null])
        var words = ""
        if let ask, !ask.close, !ask.id.isEmpty {
            if let mine = room.panes.first(where: { $0.name == ask.id && $0.conversation == ask.session }) {
                fields["frame"] = spot(mine)
                words += "\nIts window is " + said(mine) + (mine.onScreen ? "" : ", not on screen")
                    + (ask.moves ? " (your place and size, fitted to the visible frame; a drag the user is making wins)" : "") + "."
                if ask.revision != nil {
                    fields["settled"] = .bool(room.unsettled == nil)
                    words += room.unsettled.map { "\nIts height is not settled to its drawing: " + $0 + "." }
                        ?? "\nIts height has settled to this drawing at this width."
                }
            } else if room.surface == "window", ask.moves {
                words += "\nPlace and size apply only to its window in the HUD, so nothing was placed."
            }
            words += presented(room.presentations, pane: ask.id, fields: &fields)
        }
        let list = { (spots: [PaneRoom.Spot]) in spots.isEmpty ? "none" : spots.map(said).joined(separator: "; ") }
        return words + "\nThe room, in points from the main display's top-left, y down, each frame where the glass is: displays (visible "
            + "frame) " + list(room.displays) + ". The HUD's panes: " + list(room.hud) + ". Your pane windows: " + list(room.panes)
            + ". The frontmost app's windows: " + (room.front.map(list) ?? "unavailable: no other app's window shows, or the window list could not be read")
            + "."
    }

    static func presented(_ presentations: [PaneRoom.Presentation]?, pane: String, fields: inout [String: JSONValue]) -> String {
        guard let presentation = presentations?.first(where: { $0.pane == pane }) else { return "" }
        fields["presentation"] = .string(presentation.state)
        return "\n" + presentation.words
    }

    private static func spot(_ spot: PaneRoom.Spot, in room: PaneRoom) -> JSONValue {
        var fields: [String: JSONValue] = ["name": .string(spot.name), "x": .double(spot.x), "y": .double(spot.y),
                                           "width": .double(spot.width), "height": .double(spot.height),
                                           "display": .string(spot.display), "on_screen": .bool(spot.onScreen)]
        if let conversation = spot.conversation { fields["conversation"] = .string(conversation) }
        if let glass = spot.glass { fields["glass"] = glassField(glass.over(room.glass), solid: room.solid == true, source: "window") }
        if let issue = spot.issue { fields["issue"] = .string(issue) }
        return .object(fields)
    }

    private static func said(_ spot: PaneRoom.Spot, in room: PaneRoom) -> String {
        let point = { (value: Double) in ConversationPanes.amount(value.rounded()) }
        return spot.name + " at " + point(spot.x) + "," + point(spot.y) + ", " + point(spot.width) + " by " + point(spot.height)
            + (spot.name == spot.display ? "" : " on " + spot.display)
            + (spot.glass.map { ", in its own glass, " + GlassLook.said($0.over(room.glass), solid: room.solid == true) } ?? "")
            + (spot.issue.map { " (it has not drawn: " + $0 + ")" } ?? "")
    }
}
