import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AppToolExecutor+PaneLook.swift` | pane.look: the agent's own pane (or kept page, or a pane pane.show only tried) drawn by the window process apart from every window and handed to the turn as an image the way a look's pixels are, with its words, how much of its whole height was drawn (next draws the part below, of the same drawing at the same width, `PaneLooks`), the surface (its conversation, the HUD or the Work pane) and width it was drawn at and, for a live pane, the window's one presentation of it (the same a show and a room answer with), else whether the user has it on screen; a closed pane a show brings back is not drawn, and the answer says how to bring it back; no window, no drawing |

extension AppToolExecutor {
    @MainActor
    func runPaneLook(input: [String: JSONValue], turn: Turn, execution: AppActionExecution,
                     preview: (sight: ConversationPanes.Sight, group: UUID)? = nil) async throws -> JSONValue {
        let engine = NativeAgentEngine.forRoot(quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot())
        let given = JSONValue.trimmedStringOrEmpty(input["__session_id"])
        let session = given.isEmpty ? turn.session ?? "" : given
        let tried = preview?.sight
        let id = tried?.id ?? JSONValue.trimmedStringOrEmpty(input["id"])
        let page = JSONValue.trimmedStringOrEmpty(input["page"])
        let surface = JSONValue.trimmedStringOrEmpty(input["surface"])
        var fields: [String: JSONValue] = ["target": .string("pane"), "verb": .string("look")]
        if !id.isEmpty { fields["pane"] = .string(id) }
        if !page.isEmpty { fields["page"] = .string(page) }
        func refused(_ code: String, _ message: String, _ path: String?) -> JSONValue { Self.undrawn(code, message, path, fields) }
        guard id.isEmpty || page.isEmpty else {
            return refused("pane_or_page", "Pass id (your pane) or page (a kept page of your own), not both. Nothing was drawn.", "args.page")
        }
        guard surface.isEmpty || PaneDrawRequest.surfaces.contains(surface) else {
            return refused("bad_surface", "surface is conversation, hud (its window) or window (the Work pane's Pane tab). Nothing was drawn.",
                           "args.surface")
        }
        var width: Double?
        if let asked = input["width"] {
            guard let points = asked.finiteDoubleValue, PaneRoom.widths.contains(points) else {
                return refused("bad_width", "width is a number of points from " + ConversationPanes.amount(PaneRoom.widths.lowerBound) + " to "
                    + ConversationPanes.amount(PaneRoom.widths.upperBound) + ", as pane.show's. Nothing was drawn.", "args.width")
            }
            width = points
        }
        guard let sink = execution.localImageSink else {
            return refused("no_turn_to_show", "pane.look shows pixels to a turn, and this call has none to show them in. Nothing was drawn.", nil)
        }
        if input["next"]?.boolValue == true {
            return try await nextLook(id: id, page: page, width: width, session: session, turn: turn, engine: engine, sink: sink, fields: fields)
        }
        if tried != nil, !sink.round.hasRoom { return refused("image_not_shown", LocalToolImage.roundFull, nil) }
        let face: PartFace
        let levers: [PartFace.Section]
        let title: String
        let words: String
        let key: String
        var pane: String?
        var glass: GlassLook?
        var stands: ViewHost?
        var entry = PaneEntry(id)
        if let tried {
            face = tried.face
            levers = tried.levers
            title = tried.title
            words = tried.words
            pane = tried.id
            glass = tried.glass
            stands = tried.host
            key = PageFaceKey.pane(session, tried.id)
        } else if page.isEmpty {
            let sight: ConversationPanes.Sight
            do { sight = try await engine.panes.sight(session: session, id: id) } catch {
                let refusal = ConversationPanes.refusal(error)
                return refused(refusal.failure.code, refusal.failure.message, refusal.path)
            }
            face = sight.face
            levers = sight.levers
            title = sight.title
            words = sight.words
            pane = sight.id
            glass = sight.glass
            stands = sight.host
            entry = sight.entry
            key = PageFaceKey.pane(session, sight.id)
        } else {
            let inventory = await engine.pages.authoredPageCatalog()
            if let failure = inventory.failure { return refused(failure.code, failure.message, "args.page") }
            switch inventory.catalog?.claims[page] {
            case .success?: break
            case .failure(let failure)?: return refused(failure.code, failure.message, "args.page")
            case nil:
                let names = inventory.catalog?.claims.compactMap { key, claim -> String? in
                    if case .success = claim { return key }
                    return nil
                }.sorted() ?? []
                let kept = names.isEmpty ? "I have no available kept pages." : "My kept pages: " + names.joined(separator: ", ") + "."
                return refused("no_page", "I couldn't draw \(page). " + kept, "args.page")
            }
            let snapshot = await engine.pages.refresh(page: page)
            guard let snapshot, let drawn = snapshot.drawnFace else {
                if let failure = snapshot?.error { return refused(failure.code, failure.message, "args.page") }
                return refused("page_unready", "\(page) has given no face yet. Nothing was drawn.", nil)
            }
            face = drawn
            levers = snapshot.levers ?? []
            title = drawn.title ?? page
            words = "Your page \u{201C}\(title)\u{201D} (\(page)) reads now:\n" + drawn.text()
            key = page
        }
        let request = PaneDrawRequest(face: face, levers: levers, title: title, session: page.isEmpty ? session : nil,
                                      pane: pane, host: stands, page: page.isEmpty ? nil : page, surface: surface.isEmpty ? nil : surface, width: width,
                                      glass: glass, turn: turn.id)
        let drawing: PaneDrawing
        switch await Self.drawn(request, engine: engine) {
        case .success(let made): drawing = made
        case .failure(let failure): return refused(failure.code, failure.message, nil)
        }
        let measure = switch drawing.widthFrom {
        case "asked": "the width you asked"
        case "on_screen": drawing.surface == "hud" ? "its window's own size now" : "the width it is drawn at now"
        case "on_screen_limited": "its on-screen width, held to the drawing range"
        case "conversation": "the conversation's width"
        case "work_pane": "the Work pane's width as the user last set it"
        default: "a default width: it is on screen nowhere that gives one"
        }
        let look = PaneLooks.Look(key: key, request: request, measure: measure, title: title, words: words, preview: preview?.group, revision: entry.revision,
                                  to: drawing.to, whole: drawing.whole)
        return try await looked(drawing, look: look, lead: nil, turn: turn, engine: engine, sink: sink, entry: entry, fields: fields)
    }

    private static func undrawn(_ code: String, _ message: String, _ path: String?, _ fields: [String: JSONValue]) -> JSONValue {
        var extra = fields
        extra["effects"] = .string("none")
        if let path { extra["argument_path"] = .string(path) }
        return interactionFailure(code, message, extra: extra)
    }

    private static func drawn(_ request: PaneDrawRequest, engine: NativeAgentEngine) async -> Result<PaneDrawing, PartCallError> {
        func refused(_ code: String, _ message: String) -> Result<PaneDrawing, PartCallError> { .failure(PartCallError(code: code, message: message)) }
        guard await engine.faceActs.hasRenderer else {
            return refused("no_window", "No window process is connected, so nothing can draw it. Nothing was drawn.")
        }
        do {
            switch try await engine.faceActs.call(.drawPane(request)) {
            case .paneDrawn(let drawn): return .success(drawn)
            case .failed(let failure), .refused(let failure): return refused(failure.code, failure.message)
            case .cancelled: return refused("cancelled", "The drawing was cancelled. Nothing was drawn.")
            default: return refused("draw_reply_invalid", "The window answered with no drawing. Nothing was drawn.")
            }
        } catch is CancellationError {
            return refused("cancelled", "The drawing was cancelled. Nothing was drawn.")
        } catch {
            return refused((error as? WireFailure)?.code ?? "no_window", error.localizedDescription)
        }
    }

    @MainActor
    private func nextLook(id: String, page: String, width: Double?, session: String, turn: Turn, engine: NativeAgentEngine, sink: LocalToolImage.Sink,
                          fields: [String: JSONValue]) async throws -> JSONValue {
        func refused(_ code: String, _ message: String, _ path: String?) -> JSONValue { Self.undrawn(code, message, path, fields) }
        let key = !page.isEmpty ? page : id.isEmpty ? nil : PageFaceKey.pane(session, id)
        guard let last = turn.paneLooks?.last(key, width: width) else {
            return refused("nothing_looked_at", "next draws the part below the last look of this turn, and this turn has not looked at "
                + (key == nil ? "a pane or page" : page.isEmpty ? "the pane \(id)" : "the page \(page)") + ". Look at it without next first. Nothing was drawn.",
                "args.next")
        }
        guard last.to < last.whole else {
            return refused("whole_seen", "You have seen all \(ConversationPanes.amount(last.whole.rounded())) points of \u{201C}\(last.title)\u{201D}. "
                + "Look without next to see it as it is now. Nothing was drawn.", "args.next")
        }
        var request = last.request
        request.from = max(0, last.to - PaneLooks.overlap)
        let drawing: PaneDrawing
        switch await Self.drawn(request, engine: engine) {
        case .success(let made): drawing = made
        case .failure(let failure): return refused(failure.code, failure.message, nil)
        }
        var lead: String?
        if !last.tried, let pane = last.request.pane {
            let now = try? await engine.panes.sight(session: last.request.session ?? session, id: pane)
            if now?.revision != last.revision || now?.face != last.request.face {
                lead = "The view has changed since that look; this is still the drawing you began. Look without next to see it as it is now."
            }
        }
        var look = last
        (look.to, look.whole) = (drawing.to, drawing.whole)
        return try await looked(drawing, look: look, lead: lead, turn: turn, engine: engine, sink: sink, entry: PaneEntry(look.request.pane ?? ""),
                                fields: fields)
    }

    @MainActor
    private func looked(_ drawing: PaneDrawing, look: PaneLooks.Look, lead: String?, turn: Turn, engine: NativeAgentEngine,
                        sink: LocalToolImage.Sink, entry given: PaneEntry, fields: [String: JSONValue]) async throws -> JSONValue {
        var entry = given
        let page = look.request.page ?? "", title = look.title
        let size = ConversationPanes.amount(drawing.width) + "pt " + drawing.surface
        let name = look.tried ? size + " · " + title : "pane " + (page.isEmpty ? title : page)
        let delivered = LocalToolImage.deliver(drawing.png, name: name, sink: sink)
        guard case .object(let delivery) = delivered, delivery["status"] == .string("ok") else {
            return Self.undrawn("image_not_shown", "It was drawn, but its pixels could not be shown in this turn: "
                + (delivered.objectValue?["error"]?.stringValue ?? "no reason was given.") + (look.tried ? "" : "\n" + look.words), nil, fields)
        }
        var held = look
        held.request.surface = drawing.surface
        held.request.width = drawing.width
        turn.paneLooks?.hold(held)
        let presented = look.tried ? nil : drawing.presentation
        let onScreen = if let presented { presented.state == PaneRoom.Presentation.visible }
            else if !look.tried { await engine.pages.seen(look.key) } else { false }
        let ground = switch drawing.surface {
        case PaneDrawRequest.conversation: "its place in the conversation"
        case "hud": "its HUD window (its glass solid, as under Reduce Transparency)"
        default: "the window's Work pane, Pane tab"
        }
        let place = drawing.showing.map { $0 == "hud" ? ", in the HUD" : $0 == PaneDrawRequest.conversation ? ", in the conversation" : ", in the window" } ?? ""
        let sight = presented.map(\.words)
            ?? (onScreen ? "The user has it on screen now" + place + "." : "The user does not have it on screen now.")
        let points = { (value: Double) in ConversationPanes.amount(value.rounded()) }
        let more = drawing.to < drawing.whole
        let extent = drawing.from == 0 && !more ? "the whole of it, " + points(drawing.whole) + " points tall"
            : "points " + points(drawing.from) + " to " + points(drawing.to) + " of its " + points(drawing.whole)
        entry.page = page.isEmpty ? nil : page
        entry.presentation = presented?.state
        entry.imagePixels = delivery["image_pixels"]?.boolValue
        entry.name = delivery["name"]?.stringValue
        entry.surface = drawing.surface
        entry.width = drawing.width
        entry.pixelWidth = delivery["width"]?.exactIntegerValue
        entry.pixelHeight = delivery["height"]?.exactIntegerValue
        entry.onScreen = onScreen
        entry.drawnFrom = drawing.from
        entry.drawnTo = drawing.to
        entry.drawnOf = drawing.whole
        entry.drawnHasMore = more
        var receipt: [String: JSONValue] = [:]
        receipt["note"] = delivery["note"]
        if more {
            var args: [String: JSONValue] = ["next": .bool(true)]
            if let pane = look.request.pane { args["id"] = .string(pane) } else if !page.isEmpty { args["page"] = .string(page) }
            if look.tried { args["width"] = .double(drawing.width) }
            receipt["next_call"] = .object(["action": .string("pane.look"), "args": .object(args)])
        }
        if look.tried, look.request.from == nil {
            receipt["detail"] = .string(size + ", " + extent)
            return try entry.answer(status: "ok", receipt)
        }
        receipt["detail"] = .string("I drew “\(title)” alone at 2× for \(ground), " + points(drawing.width)
            + " points wide (\(look.measure)), \(extent). mac.act and mac.point can't target this drawing. "
            + (lead.map { $0 + " " } ?? "") + sight + "\n" + look.words)
        return try entry.answer(status: "ok", receipt)
    }
}
