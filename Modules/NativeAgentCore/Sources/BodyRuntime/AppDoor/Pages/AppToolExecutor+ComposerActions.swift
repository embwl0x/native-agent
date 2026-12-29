import SenseCore
import MacNerves
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
// Blueprint: | `AppToolExecutor+ComposerActions.swift` | Read and act on a held composer, show a made piece at a version or its newest, answered by what the window shows, and show, set and close the agent's panes (a dry show drawing one admitted face at each requested width, a show of a design the turn holds answering what it draws differently, `AppToolExecutor+HeldDesign`), one given no place going into the conversation, an address alone (`of` with no view) or place:"card" resting as its line in the card (`paneGiven`), a place or size remembered only as the window accepted it, for the showing that asked |

extension AppToolExecutor {
    @MainActor
    func composerRead(sessionId: String, turn: Turn) async throws -> JSONValue {
        guard let appModel = quietHost() else {
            return ChatToolOutcome.refusedBeforeRunning(Self.interactionFailure(
                "app_window_unavailable",
                "The app's own composer is not available in this process."
            ))
        }
        switch await appModel.composerState(sessionId: sessionId, turn: turn) {
        case .state(let state): return try state.answer(status: "ok")
        case .refused(let refusal): return .object(refusal)
        }
    }

    @MainActor
    func runComposerAction(
        verb: String, input: [String: JSONValue], surface: String, host appModel: any QuietToolHost, turn: Turn,
        execution: AppActionExecution
    ) async throws -> JSONValue {
        var input = Self.paneGiven(input, verb: verb)
        if verb == "show_pane", let face = input["face"] { input["face"] = Self.fixedFace(face) }
        let until: ConversationPanes.Until?
        do throws(PartCallError) { until = try ConversationPanes.admitUntil(verb: verb, input: input) }
        catch let refused {
            return Self.interactionFailure(refused.code, refused.message, extra: ["target": .string("pane"), "verb": .string("show"),
                                                                                  "effects": .string("none"), "argument_path": .string("args.until")])
        }
        if input["dry"]?.boolValue == true, verb != "show_pane" || JSONValue.trimmedStringOrEmpty(input["value"]) != "face"
            || input["close"]?.boolValue == true || !["face", "code", "of"].contains(where: { input[$0] != nil }) {
            return Self.interactionFailure("dry_needs_face", "dry tries a view before it is shown: pane.show with the of, "
                + "face or code to try, and no close. Nothing was shown.", extra: ["target": .string("pane"), "verb": .string("show"),
                "effects": .string("none"), "argument_path": .string("args.dry")])
        }
        if let widths = input["widths"] {
            guard verb == "show_pane", input["dry"]?.boolValue == true, input["width"] == nil,
                  let sizes = widths.arrayValue, !sizes.isEmpty,
                  sizes.allSatisfy({ $0.finiteDoubleValue.map { PaneRoom.widths.contains($0) } == true }) else {
                return Self.interactionFailure("bad_widths", "Use widths only with dry:true, in place of width. Give one or more widths of 160–8000 points.",
                    extra: ["target": .string("pane"), "verb": .string("show"), "effects": .string("none"), "argument_path": .string("args.widths")])
            }
        }
        let sessionId = JSONValue.trimmedStringOrEmpty(input["session_id"])
        let posture: QuietPosture?
        let attachments: [URL]
        switch await composerGate(verb: verb, input: input, host: appModel, turn: turn) {
        case .failure(let refusal): return refusal.answer
        case .success(let ready): (posture, attachments) = ready
        }
        let reachesUser: Bool
        do { reachesUser = try await Self.reachesUser(surface: surface, fullMac: posture?.name == Self.fullMacModeName,
                                               dataRoot: appModel.dataRootOverride ?? PersistenceCore.defaultDataRoot(), turn: turn) }
        catch { return ChatToolOutcome.failure(error: error, tool: "interaction_act", effects: ToolFailureError.Effects.none) }
        guard verb != "show_pane" || !JSONValue.trimmedStringOrEmpty(input["value"]).isEmpty else {
            return Self.interactionFailure("view_required", "pane.show takes of (the address of what to show), view:\"face\" with a face or code, "
                + "or view:\"make\", \"table\", \"steps\" or \"screen\". Nothing was shown.", extra: ["target": .string("pane"), "verb": .string("show"),
                "effects": .string("none"), "argument_path": .string("args.view")])
        }
        let hides = verb == "hide_pane" && (input["id"] != nil || input["all"]?.boolValue == true)
        let faces = verb == "show_pane" && JSONValue.trimmedStringOrEmpty(input["value"]) == "face"
        if let given = input["glass"], given != .null, !faces || input["close"]?.boolValue == true || JSONValue.trimmedStringOrEmpty(input["id"]).isEmpty {
            return Self.interactionFailure("glass_without_face", "glass goes with pane.show view:\"face\" and the pane's id. "
                + GlassLook.teaching + " Nothing was shown.", extra: ["target": .string("pane"), "verb": .string("show"),
                                                                     "effects": .string("none"), "argument_path": .string("args.glass")])
        }
        if verb == "set_pane" || hides || faces {
            return try await facePane(verb == "set_pane" ? "set" : hides ? "hide" : "show", input: input, until: until,
                                      reachesUser: reachesUser, host: appModel, turn: turn, execution: execution)
        }
        let made: MadeAsk?
        switch Self.madeAsk(input, verb: verb, dataRoot: appModel.dataRootOverride ?? PersistenceCore.defaultDataRoot()) {
        case .success(let ask): made = ask
        case .failure(let refusal): return refusal.answer
        }
        let outcome = await appModel.runComposer(
            verb: verb,
            value: JSONValue.trimmedStringOrEmpty(input["value"]),
            choice: JSONValue.trimmedStringOrEmpty(input["choice"]),
            sessionId: sessionId,
            attachments: attachments,
            reachesUser: reachesUser,
            turnSessionId: JSONValue.trimmedStringOrEmpty(input["__session_id"]), made: made, turn: turn
        )
        if let refusal = Self.composerFailure(outcome, verb: verb) { return refusal }
        if ["set_persona", "check_updates", "speak", "write_scratch", "show_browser"].contains(verb) {
            return try HostChange(outcome.detail, changed: outcome.changed).answer(status: outcome.status, ["decided_by": .string("agent")])
        }
        if verb == "set_page" {
            let navigation = outcome.navigation
            return try HostChange(outcome.detail, changed: outcome.changed)
                .answer(status: outcome.status, ["_page_observation": .object(Self.pageObservation(navigation))])
        }
        let receipt: [String: JSONValue] = ["changed": .bool(outcome.changed), "detail": .string(outcome.detail), "decided_by": .string("agent")]
        if verb.hasSuffix("_pane") {
            var entry = PaneEntry()
            if verb == "show_pane" {
                if made != nil { entry.shows = Self.shows(outcome.made) }
                let visible = outcome.paneVisible ?? (outcome.made?.state == .shown)
                entry.presentation = visible ? PaneRoom.Presentation.visible : "unconfirmed"
                entry.onScreen = visible
            }
            return try entry.answer(status: outcome.status, receipt)
        }
        guard case .state(var state) = await appModel.composerState(sessionId: sessionId, turn: turn) else {
            return try HostChange(outcome.detail, changed: outcome.changed).answer(status: outcome.status, receipt)
        }
        state.changed = outcome.changed
        state.detail = outcome.detail
        return try state.answer(status: outcome.status, receipt)
    }

    @MainActor
    private func facePane(_ verb: String, input: [String: JSONValue], until: ConversationPanes.Until?, reachesUser: Bool,
                          host: any QuietToolHost, turn: Turn, execution: AppActionExecution) async throws -> JSONValue {
        let session = JSONValue.trimmedStringOrEmpty(input["__session_id"])
        let id = JSONValue.trimmedStringOrEmpty(input["id"])
        let engine = NativeAgentEngine.forRoot(host.dataRootOverride ?? PersistenceCore.defaultDataRoot())
        let panes = engine.panes
        let held = session.isEmpty ? turn.session ?? "" : session
        let placed = Self.placesPane(input)
        let out = await panes.takesOut(session: held, id: id, placed: placed, turn: turn)
        let fence: @MainActor @Sendable () async -> QuietComposerOutcome? = {
            await host.composerFence(verb: "show_pane", value: out ? "face" : PaneDrawRequest.conversation, sessionId: "", reachesUser: reachesUser,
                                     turnSessionId: session, turn: turn)
        }
        if let fenced = await fence(),
           let refusal = Self.composerFailure(fenced, verb: verb + "_pane") {
            return Self.paneRefusal(refusal, verb: verb, id: id)
        }
        let checkPresentation: ConversationPanes.PresentationCheck = {
            if let refusal = await fence()?.refusal {
                throw PartCallError(code: refusal.reason, message: refusal.detail)
            }
        }
        var fields: [String: JSONValue] = ["target": .string("pane"),
                                           "verb": .string(verb == "hide" || input["close"]?.boolValue == true ? "close" : verb)]
        if !id.isEmpty { fields["pane"] = .string(id) }
        var entry = PaneEntry(id)
        var receipt: [String: JSONValue] = [:]
        var asked: [String: Double] = [:]
        for (key, range) in [("x", PaneRoom.positions), ("y", PaneRoom.positions), ("width", PaneRoom.widths), ("height", PaneRoom.heights)] {
            guard let given = input[key] else { continue }
            guard let points = given.finiteDoubleValue, range.contains(points) else {
                fields["effects"] = .string("none")
                fields["argument_path"] = .string("args." + key)
                return Self.interactionFailure("bad_frame", Self.frameRule + " Nothing was shown.", extra: fields)
            }
            asked[key] = points
        }
        let rests = input[Self.restsKey]?.boolValue == true
        let place = JSONValue.trimmedStringOrEmpty(input["place"])
        guard place.isEmpty || PaneRoom.places.contains(place) else {
            fields["effects"] = .string("none")
            fields["argument_path"] = .string("args.place")
            return Self.interactionFailure("bad_frame", Self.frameRule + " Nothing was shown.", extra: fields)
        }
        let glass: GlassLook??
        do { glass = try Self.glass(input["glass"]) } catch {
            let refused = ConversationPanes.refusal(error).failure
            fields["effects"] = .string("none")
            fields["argument_path"] = .string("args.glass")
            return Self.interactionFailure(refused.code, refused.message + " Nothing was shown.", extra: fields)
        }
        let closes = verb == "hide" || input["close"]?.boolValue == true
        let all = verb == "hide" && input["all"]?.boolValue == true
        let named = ["face", "code", "of"].contains { input[$0] != nil }
        let lists = verb == "show" && !closes && id.isEmpty && !named
        let dry = input["dry"]?.boolValue == true
        var back: ConversationPanes.Kept?
        var revision: String?
        var returned: [String] = []
        do {
            var words: String
            var changed = !lists && !dry
            if verb == "set" {
                let moved = try await panes.move(session: held, id: id, controls: input["controls"], checkPresentation: checkPresentation)
                words = moved.words
                entry = moved.entry
            } else if all {
                (words, changed, returned) = try await panes.closeAll(checkPresentation: checkPresentation)
            } else if closes {
                (words, changed, returned) = try await panes.close(session: held, id: id, checkPresentation: checkPresentation)
            } else if lists {
                try await checkPresentation()
                words = try await panes.list(session: held)
            } else {
                let door: ConversationPanes.Door? = execution.perform.map { perform in
                    { @Sendable call in try await perform("app", call.input, turn.unseeing, execution) }
                }
                let preview: ConversationPanes.Door? = execution.perform.map { perform in
                    { @Sendable call in try await perform("app", call.input.merging(["preview": .bool(true)]) { $1 }, turn.unseeing, execution) }
                }
                let shown = try await panes.show(session: held,
                    id: id, title: input["title"]?.stringValue, face: input["face"], code: input["code"]?.stringValue,
                    reads: input["reads"], keys: input["keys"], of: input["of"], rests: rests, until: until, glass: glass, dry: dry, reset: input["reset"]?.boolValue == true,
                    turn: turn, door: door, preview: preview, placed: placed, checkPresentation: checkPresentation)
                words = shown.words
                back = shown.back
                revision = shown.revision
                if let pane = shown.pane { entry = ConversationPanes.entry(pane) }
                entry.settings = shown.settings.entry
                if let design = execution.paneDesign, input["tried"] != nil, !dry {
                    words += Self.differing(shown.looked, design: design, input: input, entry: &entry)
                }
                if let tried = shown.tried {
                    words += try await drawTriedPane(tried, input: input, session: held, turn: turn, execution: execution,
                                                     entry: &entry, receipt: &receipt)
                    var requested: [String: JSONValue] = asked.mapValues(JSONValue.double)
                    if !place.isEmpty { requested["place"] = .string(place) }
                    if !requested.isEmpty { entry.requested = .object(requested) }
                    words += holdTried(input: input, session: held, id: id, looked: shown.looked, turn: turn, entry: &entry)
                }
            }
            if verb != "set", !dry {
                let shows = !closes && !all && !lists
                let restyles = shows && back == nil && input["reset"]?.boolValue != true && !named && !rests && until == nil && glass != nil
                var ask = ConversationPanes.placing(PaneRoom.Ask(session: all ? "" : held, id: all ? "" : id, turn: turn.id, close: closes,
                                                                 place: place.isEmpty ? nil : place, x: asked["x"], y: asked["y"],
                                                                 width: asked["width"], height: asked["height"], revision: revision, returned: returned),
                                                    over: out ? back : nil)
                let standing = shows ? await panes.standing(session: held, id: id) : nil
                ask.host = standing?.host
                if shows { words += Self.cardWords(rests: rests, standing: standing) }
                let reading = PaneRoom.Ask(session: held, id: "", turn: turn.id, close: false, place: nil, x: nil, y: nil, width: nil,
                                           height: nil, panes: standing.map { [$0] })
                if restyles, !ask.moves { ask.revision = nil }
                if shows, revision == nil || standing == nil {
                    entry.presentation = "closed"
                    words += "\nIt closed before its window opened, so it has no frame."
                } else if await engine.faceActs.hasRenderer,
                          case .paneRoom(let room)? = try? await engine.faceActs.call(.framePane(ask.revision == nil && shows || !changed ? reading : ask)) {
                    words += Self.roomAnswer(room, ask: ask, entry: &entry)
                    if shows, let revision, let accepted = room.accepted { await panes.placed(accepted, showing: revision) }
                } else if shows {
                    words += "\nI couldn't confirm its place on the Mac."
                }
                if shows {
                    entry.presentation = entry.presentation ?? "unconfirmed"
                    entry.onScreen = entry.presentation == PaneRoom.Presentation.visible
                }
                if case .at? = until, let revision { await panes.startExpiry(session: held, id: id, shown: revision) }
            }
            if verb == "show", !dry, !closes, !lists, named {
                turn.heldDesigns?.shown(PageFaceKey.pane(held, id))
            }
            if let revision { entry.revision = revision }
            if !changed { receipt["effects"] = .string("none") }
            receipt["changed"] = .bool(changed)
            receipt["detail"] = .string(words)
            return try entry.answer(status: "ok", receipt)
        } catch {
            let refused = ConversationPanes.refusal(error)
            fields["effects"] = .string("none")
            if error is CancellationError || refused.failure.code == "cancelled" { throw CancellationError() }
            if let path = refused.path { fields["argument_path"] = .string(path) }
            let message = holdRefusedFace(refused, input: input, session: held, id: id, turn: turn, fields: &fields)
            return Self.interactionFailure(refused.failure.code, message, extra: fields)
        }
    }

    static let restsKey = "__rests"

    @MainActor
    private func drawTriedPane(_ tried: ConversationPanes.Sight, input: [String: JSONValue], session held: String,
                               turn: Turn, execution: AppActionExecution, entry: inout PaneEntry, receipt: inout [String: JSONValue]) async throws -> String {
        var words = ""
        let widths: [JSONValue?] = input["widths"]?.arrayValue?.map { Optional($0) } ?? [input["width"]]
        let group = UUID()
        entry.tried = true
        entry.image = true
        var drawings: [PaneEntry.Drawing] = []
        for width in widths {
            try Task.checkCancellation()
            var look: [String: JSONValue] = ["__session_id": .string(held)]
            look["width"] = width
            let drawn = try await runPaneLook(input: look, turn: turn, execution: execution, preview: (tried, group))
            let fields = drawn.objectValue ?? [:]
            let imaged = fields["status"] == .string("ok")
            if !imaged { entry.image = false }
            if widths.count == 1 {
                entry.drawnFrom = fields["drawn_from"]?.finiteDoubleValue
                entry.drawnTo = fields["drawn_to"]?.finiteDoubleValue
                entry.drawnOf = fields["drawn_of"]?.finiteDoubleValue
                entry.drawnHasMore = fields["drawn_has_more"]?.boolValue
                receipt["next_call"] = fields["next_call"]
                words += "\n" + (imaged ? "Attached: " : "Undrawn: ")
                    + (fields["error"]?.stringValue ?? fields["detail"]?.stringValue ?? "no reason was given.")
            } else {
                let error = imaged ? nil : fields["error"]?.stringValue ?? fields["detail"]?.stringValue ?? "No drawing came."
                let sample = PaneEntry.Drawing(width: width?.finiteDoubleValue, surface: fields["surface"]?.stringValue,
                                               name: fields["name"]?.stringValue, nextCall: fields["next_call"], error: error)
                drawings.append(sample)
            }
        }
        if !drawings.isEmpty { entry.drawings = drawings }
        return words
    }

    private static func cardWords(rests: Bool, standing: PaneRoom.Standing?) -> String {
        guard let standing else { return "" }
        switch standing.host {
        case .card?:
            return "\nIt stays live on your card. Press its line to open it."
        case .desktop?: return rests ? "\nThe user took it out, so it stays where they put it." : ""
        case .work?, nil: return rests ? "\nThe HUD is not up, so it is in the conversation; its line rests in the card when the HUD comes up." : ""
        }
    }

    private static func paneGiven(_ given: [String: JSONValue], verb: String) -> [String: JSONValue] {
        guard verb == "show_pane" else { return given }
        var input = tableApart(given.filter { $0.key != restsKey && !(["of", "face", "code"].contains($0.key) && $0.value == .null) }, verb: verb)
        let bare = JSONValue.trimmedStringOrEmpty(input["value"]).isEmpty
        if bare, ["of", "face", "code", "id"].contains(where: { input[$0] != nil }) { input["value"] = .string("face") }
        guard input["value"] == .string("face") else { return input }
        let rested = JSONValue.trimmedStringOrEmpty(input["place"]) == PaneRoom.card
        if rested { input["place"] = nil }
        if !placesPane(input), rested || bare && input["of"] != nil && input["face"] == nil && input["code"] == nil { input[restsKey] = .bool(true) }
        if let of = input["of"], JSONValue.trimmedStringOrEmpty(input["id"]).isEmpty { input["id"] = .string(ConversationPanes.id(of: of)) }
        return input
    }

    private static func tableApart(_ input: [String: JSONValue], verb: String) -> [String: JSONValue] {
        guard verb == "show_pane", JSONValue.trimmedStringOrEmpty(input["value"]) == "make",
              JSONValue.trimmedStringOrEmpty(input["choice"]) == BoardDocument.tableRef else { return input }
        return input.filter { $0.key != "choice" }.merging(["value": .string("table")]) { $1 }
    }

    private static func madeAsk(_ input: [String: JSONValue], verb: String, dataRoot: URL) -> Result<MadeAsk?, GateRefusal> {
        func refused(_ code: String, _ message: String, _ path: String) -> Result<MadeAsk?, GateRefusal> {
            .failure(GateRefusal(answer: interactionFailure(code, message + " Nothing was shown.", extra: [
                "target": .string("pane"), "verb": .string("show"), "effects": .string("none"), "argument_path": .string(path)])))
        }
        let asked = JSONValue.trimmedScalarTextOrEmpty(input["version"]), ref = JSONValue.trimmedStringOrEmpty(input["choice"])
        guard verb == "show_pane", JSONValue.trimmedStringOrEmpty(input["value"]) == "make", !ref.isEmpty else {
            return asked.isEmpty ? .success(nil) : refused("version_without_piece", "version goes with pane.show view:\"make\" and the piece's ref.", "args.version")
        }
        let number = Int(asked)
        guard asked.isEmpty || asked == "newest" || (number ?? 0) > 0 else {
            return refused("bad_version", "version is one version's number, or \"newest\" to follow the newest.", "args.version")
        }
        let meta: MakeStudio.Meta?
        do { meta = try MakeStudio(dataRoot: dataRoot).showing(ref, version: number) }
        catch { return refused("make_unreadable", "I couldn't open \(ref). " + error.localizedDescription, "args.ref") }
        guard let meta, !meta.versions.isEmpty || number != nil else { return refused("no_piece", "Make holds no piece \(ref).", "args.ref") }
        if let number, meta.made(number) == nil {
            return refused("no_version", "\(ref) has no version \(number); it has " + meta.all.map { String($0.n) }.joined(separator: ", ") + ".", "args.version")
        }
        return .success(MadeAsk(version: number.map(String.init)))
    }

    private static func shows(_ sight: MadeSight?) -> PaneEntry.Piece {
        .init(confirmed: sight != nil, ref: sight?.reference, version: sight?.version.flatMap { Int($0) }, newest: sight?.newest.flatMap { Int($0) },
              pickedByUser: sight?.userPicked)
    }

    private static func pageObservation(_ navigation: NavigationReceipt?) -> [String: JSONValue] {
        func location(_ page: String, item: String?) -> JSONValue {
            .object(["page": .string(page), "item": item.map(JSONValue.string) ?? .null])
        }
        var fields: [String: JSONValue] = [:]
        let expected = navigation?.destination
        let expectedItem = expected?.page == "chat" ? expected?.session : expected?.item
        if let expected { fields["expected"] = location(expected.page, item: expectedItem) }
        guard let scene = navigation?.landed, scene.mounted, let seen = scene.destination, let expected else {
            fields["reason"] = .string(navigation?.reason ?? "The mounted destination could not be read.")
            return fields
        }
        let seenItem = seen.page == "chat" ? scene.selectedSession.flatMap { $0.isEmpty ? nil : $0 } : seen.item
        fields["seen"] = location(seen.page, item: seenItem)
        fields["scene_id"] = .string(scene.id.uuidString)
        if let reason = navigation?.reason {
            fields["reason"] = .string(reason)
        } else if expected.page == seen.page, expectedItem != nil, seenItem == nil {
            fields["reason"] = .string("The mounted page did not identify its item.")
        } else {
            fields["matches"] = .bool(expected.page == seen.page && (expectedItem == nil || expectedItem == seenItem))
        }
        return fields
    }

    @MainActor
    func composerRefusal(verb: String, input: [String: JSONValue], surface: String, host: any QuietToolHost, turn: Turn) async -> JSONValue? {
        let input = Self.paneGiven(input, verb: verb)
        let posture: QuietPosture?
        switch await composerGate(verb: verb, input: input, host: host, turn: turn) {
        case .failure(let refusal): return refusal.answer
        case .success(let ready): posture = ready.0
        }
        let reachesUser: Bool
        do { reachesUser = try await Self.reachesUser(surface: surface, fullMac: posture?.name == Self.fullMacModeName,
                                               dataRoot: host.dataRootOverride ?? PersistenceCore.defaultDataRoot(), turn: turn) }
        catch { return ChatToolOutcome.failure(error: error, tool: "interaction_act", effects: ToolFailureError.Effects.none) }
        let pane = verb == "set_pane"
        let face = pane || verb == "show_pane" && JSONValue.trimmedStringOrEmpty(input["value"]) == "face"
        let given = JSONValue.trimmedStringOrEmpty(input["__session_id"])
        let panes = NativeAgentEngine.forRoot(host.dataRootOverride ?? PersistenceCore.defaultDataRoot()).panes
        let out = await panes.takesOut(session: given.isEmpty ? turn.session ?? "" : given,
            id: JSONValue.trimmedStringOrEmpty(input["id"]), placed: Self.placesPane(input), turn: turn)
        return await host.composerFence(
            verb: pane ? "show_pane" : verb,
            value: face && !out ? PaneDrawRequest.conversation : pane ? "face" : JSONValue.trimmedStringOrEmpty(input["value"]),
            sessionId: JSONValue.trimmedStringOrEmpty(input["session_id"]),
            reachesUser: reachesUser,
            turnSessionId: JSONValue.trimmedStringOrEmpty(input["__session_id"]), turn: turn
        ).flatMap { Self.composerFailure($0, verb: verb) }.map {
            face ? Self.paneRefusal($0, verb: pane ? "set" : "show", id: JSONValue.trimmedStringOrEmpty(input["id"])) : $0
        }
    }

    private static func placesPane(_ input: [String: JSONValue]) -> Bool {
        ["place", "x", "y"].contains { input[$0].map { $0 != .null } == true }
    }

    private static func paneRefusal(_ refusal: JSONValue, verb: String, id: String) -> JSONValue {
        guard case .object(var fields) = refusal else { return refusal }
        fields["target"] = .string("pane")
        fields["verb"] = .string(verb)
        fields["element"] = nil
        if !id.isEmpty { fields["pane"] = .string(id) }
        return .object(fields)
    }

    @MainActor
    private func composerGate(
        verb: String, input: [String: JSONValue], host: any QuietToolHost, turn: Turn
    ) async -> Result<(QuietPosture?, [URL]), GateRefusal> {
        let dataRoot = host.dataRootOverride ?? PersistenceCore.defaultDataRoot()
        var posture: QuietPosture?
        if verb != "check_updates" {
            guard let fresh = await Self.freshQuietPosture(dataRoot: dataRoot) else {
                return .failure(GateRefusal(answer: Self.interactionFailure(
                    "trust_mode_unreadable",
                    "The saved Trust policy does not say which mode this Mac is in, so nothing is "
                    + "changed. The user can set the mode in Trust."
                )))
            }
            guard fresh.changesAllowed else {
                return .failure(GateRefusal(answer: Self.interactionFailure(
                    "trust_mode_read_only",
                    "Working the composer is a write, and \(fresh.name) is the posture that changes "
                    + "nothing at all — the user's standing choice, and only they lift it.",
                    extra: ["trust_mode": .string(fresh.name)]
                )))
            }
            posture = fresh
        }
        var attachments: [URL] = []
        for raw in Self.attachmentPaths(input["attachments"]) {
            switch await SecurityCenter.fencedAttachment(raw, dataRoot: dataRoot, turn: turn) {
            case .success(let file): attachments.append(file)
            case .failure(let refusal):
                return .failure(GateRefusal(answer: Self.interactionFailure(
                    refusal.reason, refusal.detail,
                    extra: ["target": .string("composer"), "verb": .string(verb), "attachment": .string(raw)]
                )))
            }
        }
        return .success((posture, attachments))
    }

    private static func composerFailure(_ outcome: QuietComposerOutcome, verb: String) -> JSONValue? {
        outcome.refusal.map { refusal in
            interactionFailure(
                refusal.reason, refusal.detail,
                extra: [
                    "target": .string(verb.hasSuffix("_pane") ? "pane" : "composer"),
                    "verb": .string(verb),
                    "element": .string(outcome.element),
                    "effects": .string(refusal.effects.rawValue),
                    "remedy": outcome.remedy ?? .null,
                ]
            )
        }
    }

    private static func attachmentPaths(_ value: JSONValue?) -> [String] {
        switch value {
        case .string(let one)?: return [one].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        case .array(let many)?: return many.map(JSONValue.trimmedStringOrEmpty).filter { !$0.isEmpty }
        default: return []
        }
    }
}
