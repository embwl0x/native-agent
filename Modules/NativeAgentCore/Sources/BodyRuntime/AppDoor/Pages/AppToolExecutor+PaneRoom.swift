import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AppToolExecutor+PaneRoom.swift` | The room pane.room reads and pane.show and pane.hide answer with: the own window frame, as applied, of a pane out of its conversation, each display's visible frame, the HUD's panes, every pane window of the agent's and the frontmost app's windows (name and frame), as fields with their coordinate origin, and the rule for place, x, y, width and height; hud.set: the HUD chat and layout lock through the window, and the standing choice saved in the preferences with no window needed: the HUD's glass (`glass`, a `GlassLook` or default), hud.set saying the glass as saved and pane.room as the window resolved it (whether Reduce Transparency draws it solid included), with its measured contrasts; a show's answer saying whether its height settled to the revision it showed, or why not; which part of a place or size was not applied because the layout is locked or the user's hand has the pane (`held`); a show's answer saying the window's one presentation of the pane (`presentation`) and a room's saying each pane this conversation holds (`presentations`), in the window's words, from the host each pane is out to as this body knows it and the presentation the window has mounted, never a guess from the mode; a glass argument read once (`glass`); pane.room also says which panes kept did not come back, and this conversation's closed panes a show brings back |

extension AppToolExecutor {
    static var frameRule: String {
        let span = { (range: ClosedRange<Double>) in ConversationPanes.amount(range.lowerBound) + " to " + ConversationPanes.amount(range.upperBound) }
        return "place is " + PaneRoom.card + " (it rests as its line in my card) or one of " + PaneRoom.places.joined(separator: ", ") + ", on the display the pane is on; x and y put the pane's "
            + "top-left corner in points from the main display's top-left, y down (" + span(PaneRoom.positions) + ", any display); width is "
            + span(PaneRoom.widths) + " and height " + span(PaneRoom.heights) + " points. x or y beside place moves only that axis, and the "
            + "window fits all of them to the visible frame of the display it lands on."
    }

    @MainActor
    func runPaneRoom(input: [String: JSONValue], turn: Turn) async throws -> JSONValue {
        let engine = NativeAgentEngine.forRoot(quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot())
        let given = JSONValue.trimmedStringOrEmpty(input["__session_id"])
        let session = given.isEmpty ? turn.session ?? "" : given
        let held = await engine.panes.panes(in: session).map { PaneRoom.Standing(id: $0.id, host: $0.showing.state.host) }
        let ask = PaneRoom.Ask(session: session, id: "", turn: turn.id, close: false, place: nil, x: nil, y: nil, width: nil, height: nil,
                               panes: held)
        guard await engine.faceActs.hasRenderer, case .paneRoom(let room)? = try? await engine.faceActs.call(.framePane(ask)) else {
            return Self.interactionFailure("no_window", "No window process answered, so the room could not be read.",
                                           extra: ["target": .string("pane"), "verb": .string("room"), "effects": .string("none")])
        }
        var words = Self.roomWords(room)
        let shown = (room.presentations ?? []).filter { shown in held.contains { $0.id == shown.pane } }
        if !shown.isEmpty {
            words += "\nYour panes in this conversation, as the window presents them: "
                + shown.map { $0.pane + ": " + $0.words }.joined(separator: " ")
        }
        let glass = Self.hudGlass(drawn: room)
        words += glass.words
        let notes = await engine.panes.restoreNotes
        if !notes.isEmpty {
            words += "\nWhen panes came back: " + notes.joined(separator: " ")
        }
        let closed = await engine.panes.closedPanes(in: session)
        if !closed.isEmpty {
            words += "\n" + ConversationPanes.returnable(closed)
        }
        let panes = shown.map { shown in
            var entry = PaneEntry(shown.pane)
            entry.presentation = shown.state
            return entry
        }
        let away = closed.map { kept in
            var entry = PaneEntry(kept.id)
            entry.title = kept.title
            entry.fault = kept.fault
            return entry
        }
        return try PaneRooms(panes: panes, closed: away, room: Self.space(room), glass: glass.glass, restoreNotes: notes.isEmpty ? nil : notes)
            .answer(status: "ok", ["detail": .string(words.trimmingCharacters(in: .whitespacesAndNewlines))])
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

    static func hudGlass(drawn room: PaneRoom? = nil) -> (glass: PaneGlass, words: String) {
        guard let room else {
            let look = GlassLook.standing
            return (PaneGlass(look, source: "saved"),
                    "\nThe HUD's glass as saved (each window draws it once it reads the change): " + GlassLook.said(look) + ".")
        }
        return (PaneGlass(room.glass, solid: room.solid == true, source: "window"),
                "\nThe HUD's glass as the window draws it: " + GlassLook.said(room.glass, solid: room.solid == true) + ".")
    }

    @MainActor
    func runHUDSet(input: [String: JSONValue]) async throws -> JSONValue {
        let chat = input["chat"]?.stringValue
        let locked = input["locked"]?.boolValue
        let glass: GlassLook??
        do { glass = try Self.glass(input["glass"]) } catch {
            let refused = ConversationPanes.refusal(error).failure
            return ChatToolOutcome.refusedBeforeRunning(code: refused.code, detail: refused.message + " Nothing changed.",
                                                        extra: ["argument_path": .string("args.glass")])
        }
        guard chat != nil || locked != nil || glass != nil else {
            return ChatToolOutcome.refusedBeforeRunning(code: "hud_setting_required",
                detail: "Pass chat (away, small or open), locked (true or false), glass, or any of them.")
        }
        let engine = NativeAgentEngine.forRoot(quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot())
        if chat == nil, locked == nil {
            return try await Self.setStanding(HUDSet(), glass: glass, engine: engine, changed: false, words: "")
        }
        guard await engine.faceActs.hasRenderer else {
            return ChatToolOutcome.refusedBeforeRunning(code: "no_window",
                detail: "No window process is connected. Open NativeAgent's window to set the HUD.")
        }
        let reply: FaceReply
        do {
            reply = try await engine.faceActs.call(.setHUD(chat: chat.flatMap(HUDChat.init(named:)), locked: locked))
        } catch is CancellationError { throw CancellationError() }
        catch let failure as WireFailure where failure.code == "renderer_unavailable" {
            return ChatToolOutcome.refusedBeforeRunning(code: "no_window", detail: failure.message)
        } catch {
            return Self.failure("hud_unconfirmed", "The window did not confirm the HUD change. \(error.localizedDescription)",
                                extra: ["effects": .string("unknown")])
        }
        switch reply {
        case .hudState(let chat, let locked, let changed, let room):
            let words = "HUD chat is \(chat.rawValue) and the layout is \(locked ? "locked" : "unlocked")."
            return try await Self.setStanding(HUDSet(chat: chat.rawValue, locked: locked, room: Self.space(room)), glass: glass, engine: engine,
                                              changed: changed, words: words + Self.roomWords(room))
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

    private static func setStanding(_ set: HUDSet, glass: GlassLook??, engine: NativeAgentEngine, changed: Bool, words: String) async throws -> JSONValue {
        var set = set
        var said = words
        var moved = false
        if let glass {
            let shifts = GlassLook.standing != glass
            do { try await engine.settingsFeed.setPreference(glass.map { PartFace.Value.string($0.stored) } ?? PartFace.Value.null, key: GlassLook.key) }
            catch {
                return Self.failure("glass_unsaved", (said.isEmpty ? "" : said + "\n") + "The HUD's glass was not saved: \(error.localizedDescription)",
                                    extra: try set.fields().merging(["effects": .string(changed ? "occurred" : "none")]) { $1 })
            }
            moved = moved || shifts
        }
        let standing = hudGlass()
        set.glass = standing.glass
        said += standing.words
        if glass != nil { said += " Every HUD surface follows it; a pane's own glass (pane.show glass) is drawn over it, field by field." }
        return try set.answer(status: "ok", ["changed": .bool(changed || moved), "effects": .string(changed || moved ? "occurred" : "none"),
                                             "detail": .string(said.trimmingCharacters(in: .whitespacesAndNewlines))])
    }

    static func roomAnswer(_ room: PaneRoom, ask: PaneRoom.Ask, entry: inout PaneEntry) -> String {
        entry.room = space(room)
        var words = ""
        if !ask.close, !ask.id.isEmpty {
            if let mine = room.panes.first(where: { $0.name == ask.id && $0.conversation == ask.session }) {
                entry.frame = spot(mine, in: room)
                words += "\nIts window is " + said(mine, in: room) + (mine.onScreen ? "" : ", not on screen")
                    + (ask.moves && room.accepted != nil && room.held == nil ? " (your place and size, fitted to the visible frame)" : "") + "."
                if let held = room.held {
                    entry.held = held
                    words += "\nNot applied: " + held + ". It is not applied later by itself."
                }
                if ask.revision != nil {
                    entry.settled = room.unsettled == nil
                    words += room.unsettled.map { "\nIts height is not settled to its drawing: " + $0 + "." }
                        ?? "\nIts height has settled to this drawing at this width."
                }
            } else if room.surface == "window", ask.moves {
                words += "\nPlace and size apply only on the desktop, in the HUD, so nothing was placed."
            }
            if let presentation = room.presentations?.first(where: { $0.pane == ask.id }) {
                entry.presentation = presentation.state
                words += "\n" + presentation.words
            }
        }
        return words + roomWords(room)
    }

    private static func roomWords(_ room: PaneRoom) -> String {
        "\nFrames in points from the main display's top left, y down."
            + (room.front == nil ? " No front window reported." : "")
    }

    private static func space(_ room: PaneRoom) -> PaneSpace {
        let spots = { (spots: [PaneRoom.Spot]) in spots.map { Self.spot($0, in: room) } }
        return PaneSpace(surface: room.surface, displays: spots(room.displays), hud: spots(room.hud), panes: spots(room.panes), front: room.front.map(spots))
    }

    private static func spot(_ spot: PaneRoom.Spot, in room: PaneRoom) -> PaneSpot {
        PaneSpot(name: spot.name, x: spot.x, y: spot.y, width: spot.width, height: spot.height, display: spot.display, onScreen: spot.onScreen,
                 sessionID: spot.conversation,
                 glass: spot.glass.map { PaneGlass($0.over(room.glass), solid: room.solid == true, source: "window") }, issue: spot.issue)
    }

    private static func said(_ spot: PaneRoom.Spot, in room: PaneRoom) -> String {
        let point = { (value: Double) in ConversationPanes.amount(value.rounded()) }
        return spot.name + " at " + point(spot.x) + "," + point(spot.y) + ", " + point(spot.width) + " by " + point(spot.height)
            + (spot.name == spot.display ? "" : " on " + spot.display)
            + (spot.glass.map { ", in its own glass, " + GlassLook.said($0.over(room.glass), solid: room.solid == true) } ?? "")
            + (spot.issue.map { " (it has not drawn: " + $0 + ")" } ?? "")
    }
}
