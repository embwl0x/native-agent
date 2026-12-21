import SenseCore
import MacNerves
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
// Blueprint: | `AppToolExecutor+ComposerActions.swift` | Read and act on a held composer |

extension AppToolExecutor {
    @MainActor
    func composerRead(sessionId: String, turn: Turn) async -> JSONValue {
        guard let appModel = quietHost() else {
            return ChatToolOutcome.refusedBeforeRunning(Self.interactionFailure(
                "app_window_unavailable",
                "The app's own composer is not available in this process."
            ))
        }
        var body = await appModel.composerState(sessionId: sessionId, turn: turn)
        if body["status"] == nil { body["status"] = .string("ok") }
        body["target"] = .string("composer")
        body["verb"] = .string("read")
        body["note"] = .string(
            "Read from the live composer's own state in process — no accessibility round "
            + "trip, and nothing was brought forward or clicked.")
        return .object(body)
    }

    @MainActor
    func runComposerAction(
        verb: String, input: [String: JSONValue], surface: String, host appModel: any QuietToolHost, turn: Turn,
        execution: AppActionExecution
    ) async throws -> JSONValue {
        let until: ConversationPanes.Until?
        do throws(PartCallError) { until = try ConversationPanes.admitUntil(verb: verb, input: input) }
        catch let refused {
            return Self.interactionFailure(refused.code, refused.message, extra: ["target": .string("pane"), "verb": .string("show"),
                                                                                  "effects": .string("none"), "argument_path": .string("args.until")])
        }
        if input["dry"]?.boolValue == true, verb != "show_pane" || JSONValue.trimmedStringOrEmpty(input["value"]) != "face"
            || input["close"]?.boolValue == true || input["face"] == nil && input["code"] == nil {
            return Self.interactionFailure("dry_needs_face", "dry tries a face or code before it is shown: pane.show view:\"face\" with the "
                + "face or code to try, and no close. Nothing was shown.", extra: ["target": .string("pane"), "verb": .string("show"),
                "effects": .string("none"), "argument_path": .string("args.dry")])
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
        let outcome = await appModel.runComposer(
            verb: verb,
            value: JSONValue.trimmedStringOrEmpty(input["value"]),
            choice: JSONValue.trimmedStringOrEmpty(input["choice"]),
            sessionId: sessionId,
            attachments: attachments,
            reachesUser: reachesUser,
            turnSessionId: JSONValue.trimmedStringOrEmpty(input["__session_id"]), turn: turn
        )
        if let refusal = Self.composerFailure(outcome, verb: verb) { return refusal }
        if verb == "set_page" {
            let navigation = outcome.navigation
            return .object(["status": .string(outcome.status), "changed": .bool(outcome.changed),
                            "detail": .string(outcome.detail),
                            "_page_observation": .object(Self.pageObservation(navigation))])
        }
        if verb == "show_pane", JSONValue.trimmedStringOrEmpty(input["value"]) == "table" {
            return .object(["status": .string(outcome.status), "target": .string("table"), "verb": .string(verb),
                            "changed": .bool(outcome.changed), "detail": .string(outcome.detail)])
        }
        var body = await appModel.composerState(sessionId: sessionId, turn: turn)
        body["status"] = .string(outcome.status)
        body["target"] = .string(verb.hasSuffix("_pane") ? "pane" : "composer")
        body["verb"] = .string(verb)
        body["element"] = .string(outcome.element)
        body["changed"] = .bool(outcome.changed)
        body["detail"] = .string(outcome.detail)
        if let posture { body["trust_mode"] = .string(posture.name) }
        body["surface"] = .string(surface)
        body["decided_by"] = .string("agent")
        body["note"] = .string(
            "Worked in process through the same action the composer's own control takes, so the "
            + "window shows it now. No accessibility round trip, nothing brought forward, and no "
            + "click was synthesized.")
        return .object(body)
    }

    @MainActor
    private func facePane(_ verb: String, input: [String: JSONValue], until: ConversationPanes.Until?, reachesUser: Bool,
                          host: any QuietToolHost, turn: Turn, execution: AppActionExecution) async throws -> JSONValue {
        let session = JSONValue.trimmedStringOrEmpty(input["__session_id"])
        let id = JSONValue.trimmedStringOrEmpty(input["id"])
        let fence: @MainActor @Sendable () async -> QuietComposerOutcome? = {
            await host.composerFence(verb: "show_pane", value: "face", sessionId: "", reachesUser: reachesUser,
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
        let engine = NativeAgentEngine.forRoot(host.dataRootOverride ?? PersistenceCore.defaultDataRoot())
        let panes = engine.panes
        let held = session.isEmpty ? turn.session ?? "" : session
        var fields: [String: JSONValue] = ["target": .string("pane"),
                                           "verb": .string(verb == "hide" || input["close"]?.boolValue == true ? "close" : verb)]
        if !id.isEmpty { fields["pane"] = .string(id) }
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
        let lists = verb == "show" && !closes && id.isEmpty && input["face"] == nil && input["code"] == nil
        let dry = input["dry"]?.boolValue == true
        var back: ConversationPanes.Kept?
        var revision: String?
        do {
            var words: String
            var changed = !lists && !dry
            if verb == "set" {
                words = try await panes.move(session: held, id: id, controls: input["controls"], checkPresentation: checkPresentation)
            } else if all {
                (words, changed) = try await panes.closeAll(checkPresentation: checkPresentation)
            } else if closes {
                (words, changed) = try await panes.close(session: held, id: id, checkPresentation: checkPresentation)
            } else if lists {
                try await checkPresentation()
                words = try await panes.list(session: held)
            } else {
                let door: ConversationPanes.Door? = execution.perform.map { perform in
                    { @Sendable call in try await perform("app", call.input, turn, execution) }
                }
                let preview: ConversationPanes.Door? = execution.perform.map { perform in
                    { @Sendable call in try await perform("app", call.input.merging(["preview": .bool(true)]) { $1 }, turn, execution) }
                }
                let shown = try await panes.show(session: held,
                    id: id, title: input["title"]?.stringValue, face: input["face"], code: input["code"]?.stringValue,
                    reads: input["reads"], keys: input["keys"], until: until, glass: glass, dry: dry,
                    turn: turn, door: door, preview: preview, checkPresentation: checkPresentation)
                words = shown.words
                back = shown.back
                revision = shown.revision
                if let tried = shown.tried {
                    var look: [String: JSONValue] = ["__session_id": .string(held)]
                    look["width"] = input["width"]
                    let drawn = (await runPaneLook(input: look, turn: turn, execution: execution, tried: tried)).objectValue ?? [:]
                    let imaged = drawn["status"] == .string("ok")
                    fields["tried"] = .bool(true)
                    fields["image"] = .bool(imaged)
                    var requested: [String: JSONValue] = asked.mapValues(JSONValue.double)
                    if !place.isEmpty { requested["place"] = .string(place) }
                    if !requested.isEmpty { fields["requested"] = .object(requested) }
                    words += imaged
                        ? "\nIts drawing is attached: " + (drawn["detail"]?.stringValue?.split(separator: "\n").first.map(String.init) ?? "")
                        : "\nNo drawing came: " + (drawn["error"]?.stringValue ?? drawn["detail"]?.stringValue ?? "no reason was given.")
                    if !requested.isEmpty { words += "\nThe place and size asked were not applied: nothing was placed, since nothing opened." }
                }
            }
            if verb != "set", !dry {
                let shows = !closes && !all && !lists
                let restyles = shows && back == nil && input["face"] == nil && input["code"] == nil && until == nil && glass != nil
                var ask = ConversationPanes.placing(PaneRoom.Ask(session: all ? "" : held, id: all ? "" : id, turn: turn.id, close: closes,
                                                                 place: place.isEmpty ? nil : place, x: asked["x"], y: asked["y"],
                                                                 width: asked["width"], height: asked["height"], revision: revision), over: back)
                if shows { await panes.placed(ask) }
                let reading = PaneRoom.Ask(session: "", id: "", turn: nil, close: false, place: nil, x: nil, y: nil, width: nil, height: nil)
                if restyles, !ask.moves { ask.revision = nil }
                if shows, revision == nil {
                    words += "\nIt closed before its window opened, so it has no frame."
                } else if await engine.faceActs.hasRenderer,
                          case .paneRoom(let room)? = try? await engine.faceActs.call(.framePane(ask.revision == nil && shows || !changed ? reading : ask)) {
                    words += Self.roomAnswer(room, ask: ask, fields: &fields)
                } else if ask.moves {
                    words += "\nNo window process answered, so the place and size were not applied."
                } else if shows {
                    words += "\nNo window process answered, so no window shows it now."
                }
                if case .at? = until, let revision { await panes.startExpiry(session: held, id: id, shown: revision) }
            }
            if verb == "show", !dry, !closes, !lists, input["face"] != nil || input["code"] != nil {
                releaseUnfinishedFace(session: held, id: id, turn: turn)
            }
            fields["status"] = .string("ok")
            fields["changed"] = .bool(changed)
            if let revision { fields["revision"] = .string(revision) }
            if !changed { fields["effects"] = .string("none") }
            fields["detail"] = .string(words)
            return .object(fields)
        } catch {
            let refused = ConversationPanes.refusal(error)
            fields["effects"] = .string("none")
            if error is CancellationError || refused.failure.code == "cancelled" { throw CancellationError() }
            if let path = refused.path { fields["argument_path"] = .string(path) }
            let message = holdUnfinishedFace(refused.failure, path: refused.path, input: input, session: held, id: id, turn: turn, fields: &fields)
            return Self.interactionFailure(refused.failure.code, message, extra: fields)
        }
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
        return await host.composerFence(
            verb: pane ? "show_pane" : verb, value: pane ? "face" : JSONValue.trimmedStringOrEmpty(input["value"]),
            sessionId: JSONValue.trimmedStringOrEmpty(input["session_id"]),
            reachesUser: reachesUser,
            turnSessionId: JSONValue.trimmedStringOrEmpty(input["__session_id"]), turn: turn
        ).flatMap { Self.composerFailure($0, verb: verb) }.map {
            face ? Self.paneRefusal($0, verb: pane ? "set" : "show", id: JSONValue.trimmedStringOrEmpty(input["id"])) : $0
        }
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
