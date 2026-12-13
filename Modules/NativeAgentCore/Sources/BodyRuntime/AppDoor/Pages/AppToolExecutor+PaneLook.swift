import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AppToolExecutor+PaneLook.swift` | pane.look: the agent's own pane (or kept page, or a pane pane.show only tried) drawn by the window process apart from every window and handed to the turn as an image the way a look's pixels are, with its words, the surface and width it was drawn at and, for a live pane, the window's one presentation of it (the same a show and a room answer with), else whether the user has it on screen; a closed pane a show brings back is not drawn, and the answer says how to bring it back; no window, no drawing |

extension AppToolExecutor {
    @MainActor
    func runPaneLook(input: [String: JSONValue], turn: Turn, execution: AppActionExecution,
                     tried: ConversationPanes.Sight? = nil) async -> JSONValue {
        let engine = NativeAgentEngine.forRoot(quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot())
        let given = JSONValue.trimmedStringOrEmpty(input["__session_id"])
        let session = given.isEmpty ? turn.session ?? "" : given
        let id = tried?.id ?? JSONValue.trimmedStringOrEmpty(input["id"])
        let page = JSONValue.trimmedStringOrEmpty(input["page"])
        let surface = JSONValue.trimmedStringOrEmpty(input["surface"])
        var fields: [String: JSONValue] = ["target": .string("pane"), "verb": .string("look")]
        if !id.isEmpty { fields["pane"] = .string(id) }
        if !page.isEmpty { fields["page"] = .string(page) }
        func refused(_ code: String, _ message: String, path: String? = nil) -> JSONValue {
            var extra = fields
            extra["effects"] = .string("none")
            if let path { extra["argument_path"] = .string(path) }
            return Self.interactionFailure(code, message, extra: extra)
        }
        guard id.isEmpty || page.isEmpty else {
            return refused("pane_or_page", "Pass id (your pane) or page (a kept page of your own), not both. Nothing was drawn.", path: "args.page")
        }
        guard surface.isEmpty || PaneDrawRequest.surfaces.contains(surface) else {
            return refused("bad_surface", "surface is hud (the HUD's look: its pane windows and page pane) or window (the Work pane's Pane tab). Nothing was drawn.",
                           path: "args.surface")
        }
        var width: Double?
        if let asked = input["width"] {
            guard let points = asked.finiteDoubleValue, PaneRoom.widths.contains(points) else {
                return refused("bad_width", "width is a number of points from " + ConversationPanes.amount(PaneRoom.widths.lowerBound) + " to "
                    + ConversationPanes.amount(PaneRoom.widths.upperBound) + ", as pane.show's. Nothing was drawn.", path: "args.width")
            }
            width = points
        }
        guard let sink = execution.localImageSink else {
            return refused("no_turn_to_show", "pane.look shows pixels to a turn, and this call has none to show them in. Nothing was drawn.")
        }
        let face: PartFace
        let levers: [PartFace.Section]
        let title: String
        let words: String
        let key: String
        var pane: String?
        var glass: GlassLook?
        if let tried {
            face = tried.face
            levers = tried.levers
            title = tried.title
            words = tried.words
            pane = tried.id
            glass = tried.glass
            key = PageFaceKey.pane(session, tried.id)
        } else if page.isEmpty {
            let sight: ConversationPanes.Sight
            do { sight = try await engine.panes.sight(session: session, id: id) } catch {
                let refusal = ConversationPanes.refusal(error)
                return refused(refusal.failure.code, refusal.failure.message, path: refusal.path)
            }
            face = sight.face
            levers = sight.levers
            title = sight.title
            words = sight.words
            pane = sight.id
            glass = sight.glass
            key = PageFaceKey.pane(session, sight.id)
        } else {
            let inventory = await engine.pages.authoredPageCatalog()
            if let failure = inventory.failure { return refused(failure.code, failure.message, path: "args.page") }
            switch inventory.catalog?.claims[page] {
            case .success?: break
            case .failure(let failure)?: return refused(failure.code, failure.message, path: "args.page")
            case nil:
                return refused("no_page", "\(page) is no kept page of your own. Nothing was drawn.", path: "args.page")
            }
            let snapshot = await engine.pages.refresh(page: page)
            guard let snapshot, let drawn = snapshot.drawnFace else {
                if let failure = snapshot?.error { return refused(failure.code, failure.message, path: "args.page") }
                return refused("page_unready", "\(page) has given no face yet. Nothing was drawn.")
            }
            face = drawn
            levers = snapshot.drawnLevers
            title = drawn.title ?? page
            words = "Your page \u{201C}\(title)\u{201D} (\(page)) reads now:\n" + drawn.text()
            key = page
        }
        guard await engine.faceActs.hasRenderer else {
            return refused("no_window", "No window process is connected, so nothing can draw it. Nothing was drawn.")
        }
        let drawing: PaneDrawing
        do {
            let request = PaneDrawRequest(face: face, levers: levers, title: title, session: page.isEmpty ? session : nil,
                                          pane: pane, page: page.isEmpty ? nil : page, surface: surface.isEmpty ? nil : surface, width: width,
                                          glass: glass, turn: turn.id)
            switch try await engine.faceActs.call(.drawPane(request)) {
            case .paneDrawn(let drawn): drawing = drawn
            case .failed(let failure), .refused(let failure): return refused(failure.code, failure.message)
            case .cancelled: return refused("cancelled", "The drawing was cancelled. Nothing was drawn.")
            default: return refused("draw_reply_invalid", "The window answered with no drawing. Nothing was drawn.")
            }
        } catch is CancellationError {
            return refused("cancelled", "The drawing was cancelled. Nothing was drawn.")
        } catch {
            return refused((error as? WireFailure)?.code ?? "no_window", error.localizedDescription)
        }
        let delivered = LocalToolImage.deliverPNG(drawing.png, name: "pane " + (page.isEmpty ? title : page) + ".png",
                                                  width: drawing.pixelWidth, height: drawing.pixelHeight, sink: sink)
        guard case .object(let delivery) = delivered, delivery["status"] == .string("ok") else {
            return refused("image_not_shown", "It was drawn, but its pixels could not be shown in this turn: "
                + (delivered.objectValue?["error"]?.stringValue ?? "no reason was given.") + "\n" + words)
        }
        let presented = tried == nil ? drawing.presentation : nil
        let onScreen = if let presented { presented.state == PaneRoom.Presentation.visible }
            else if tried == nil { await engine.pages.seen(key) } else { false }
        let ground = drawing.surface == "hud"
            ? "its HUD window (its glass in the solid ground its look takes under Reduce Transparency)"
            : "the window's Work pane, Pane tab"
        let measure = switch drawing.widthFrom {
        case "asked": "the width you asked"
        case "on_screen": drawing.surface == "hud" ? "its window's own size now" : "the width it is drawn at now"
        case "on_screen_limited": "its on-screen width limited to the drawing range"
        case "work_pane": "the Work pane's width as the user last set it"
        default: "a default width: it is on screen nowhere that gives one"
        }
        let cut = drawing.cut ? ", cut at its foot where it runs past 2400 points tall" : ""
        let place = drawing.showing.map { $0 == "hud" ? ", in the HUD" : ", in the window" } ?? ""
        let sight = presented.map(\.words)
            ?? (onScreen ? "The user has it on screen now" + place + "." : "The user does not have it on screen now.")
        if let presented { fields["presentation"] = .string(presented.state) }
        fields["status"] = .string("ok")
        fields["image_pixels"] = delivery["image_pixels"]
        fields["name"] = delivery["name"]
        fields["note"] = delivery["note"]
        fields["surface"] = .string(drawing.surface)
        fields["width"] = .double(drawing.width)
        fields["pixel_width"] = .int(Int64(drawing.pixelWidth))
        fields["pixel_height"] = .int(Int64(drawing.pixelHeight))
        fields["on_screen"] = .bool(onScreen)
        fields["detail"] = .string("A drawing of " + (page.isEmpty ? "your pane" : "your page") + " \u{201C}\(title)\u{201D} as the one renderer "
            + "draws it on \(ground), " + ConversationPanes.amount(drawing.width) + " by "
            + ConversationPanes.amount(Double(drawing.pixelHeight) / 2) + " points (\(measure)), at 2x\(cut). It was made apart "
            + "from every window: nothing else of the screen or the app is in it, and it is no frame mac.act or mac.point can aim at. "
            + sight + "\n" + words)
        return .object(fields)
    }
}
