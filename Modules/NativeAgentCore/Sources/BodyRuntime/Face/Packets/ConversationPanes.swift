import DeskCore
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ConversationPanes.swift` | `ConversationPanes`: the live faces a conversation holds as panes before they are kept (a show only tried with dry drawn, its sources admitted and answered, held nowhere and holding no live slot), each by its id under its own page key (a fixed face, whose compositions' binds draw again from its reads' answers, or code whose face(input) is drawn again from the controls the user moves and its reads' answers), read once through the calling turn, Send (drawn only on a face holding a control or an ask), Close (bound to the presentation it was drawn on, and refused, the pane left open, when the pane held then is a newer show), a closed pane kept until closed brought back by a show with its id and no face (until closed unless the call says otherwise, its reads read afresh, a drawn title drawn afresh, its addresses admitted afresh by this turn's previews, its last place handed back), Keep drawn unavailable, saying why in place, while its face fails or its resolved face (binds included) shows a source, by the same one calculation the words and the act use, its own glass look over the HUD's (kept on a re-show that gives none, published with the pane; a show with only id and glass changes the held pane's glass and publishes it, nothing else: no reads rebound, no turn renewed, no quiet pane woken), the sessions answering now (which hold their asks), one pane or every pane closed (a pane not open closes with nothing changed, said already closed), the pane a call names, the closed ones a list names (by id and the title the agent gave), and each published face's sources admitted in one step and settled as the latest read of its own presentation (an older admission never publishes over a newer show), admitted again when another pane's close frees a live slot |

public actor ConversationPanes {
    enum Face: Sendable, Equatable {
        case fixed(JSONValue)
        case code(String)
    }

    struct Pane: Sendable {
        let id: String
        let title: String
        var named: String?
        let face: Face
        let keys: JSONValue?
        var reads: [String: LiveFaces.Read]
        var given: JSONValue?
        var controls: [String: JSONValue] = [:]
        var results: [String: LiveFaces.Outcome] = [:]
        var packet: JSONValue = .null
        var faceReads: PartFace.Value?
        var drawnFrom: JSONValue?
        var failure: String?
        var published: PartFace?
        var publishedFrom: PartFace?
        var grants: [String: ResourceGrant] = [:]
        var turn: Turn?
        var preview: Door?
        var remotes: [String: PartFace.Seen] = [:]
        var addresses: Set<String> = []
        let session: String
        let instanceID = UUID()
        var shown: String
        var presentingTurn: String
        var until: Until = .closed
        var settlesWith: String? { until == .turn ? presentingTurn : nil }
        var expiry: Task<Void, Never>?
        var quiet = false
        var leaving = false
        var glass: GlassLook?
        var key: String { PageFaceKey.pane(session, id) }
    }

    struct Refused: Error {
        let failure: PartCallError
        let path: String?
    }

    typealias Door = @Sendable (PartFace.Call) async throws -> JSONValue
    typealias PresentationCheck = @MainActor @Sendable () async throws -> Void

    static let setter = "pane.set"
    static let leverRow = "pane:controls"
    static let acts: Set<String> = [setter, "pane.send", "pane.keep", "pane.close"]

    let dataRoot: URL
    let pages: PartFaces
    let live: LiveFaces
    let tools: ToolsFacade
    var held: [String: Pane] = [:]
    var gates: [String: LatestRead] = [:]
    var admitting: [String: LatestRead] = [:]
    var busy: Set<String> = []
    var endings: NotificationCenter.ObservationToken?
    var followingPieces = false
    var restoreNotes: [String] = []
    private var keeping: Set<String> = []

    init(dataRoot: URL, pages: PartFaces, live: LiveFaces, tools: ToolsFacade) {
        self.dataRoot = dataRoot
        self.pages = pages
        self.live = live
        self.tools = tools
    }

    isolated deinit {
        for pane in held.values { pane.expiry?.cancel() }
        if let endings { NotificationCenter.default.removeObserver(endings) }
    }

    func show(session: String, id given: String, title: String?, face: JSONValue?, code: String?, reads: JSONValue?, keys: JSONValue?,
              until: Until? = nil, glass: GlassLook?? = nil, dry: Bool = false, turn: Turn, door: Door?,
              preview: Door? = nil, addresses: Set<String> = [],
              checkPresentation: PresentationCheck) async throws -> (words: String, tried: Sight?, back: Kept?, revision: String?) {
        guard !session.isEmpty else {
            throw PartCallError(code: "no_conversation", message: "This turn has no conversation of its own, so no pane opens in it.")
        }
        let id = given.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else {
            throw Refused(failure: PartCallError(code: "pane_id_required",
                message: "id names the pane: a page id of your own that no page holds, such as budget."), path: "args.id")
        }
        guard face != nil || code != nil else {
            guard reads == nil else {
                throw Refused(failure: PartCallError(code: "reads_without_face", message: "reads feed a face or code; pass them with it."),
                              path: "args.reads")
            }
            try await checkPresentation()
            let key = PageFaceKey.pane(session, id)
            guard let prior = held[key] else {
                guard let back = await closedPanes(in: session).first(where: { $0.id == id && ($0.face != nil || $0.code != nil) }) else {
                    throw Self.absent(id)
                }
                var look = glass
                if look == nil, let own = back.glass { look = own }
                let shown = try await show(session: session, id: id, title: back.title, face: back.face, code: back.code, reads: back.reads,
                                           keys: back.keys, until: until ?? .closed, glass: look, turn: turn, door: door,
                                           preview: preview, checkPresentation: checkPresentation)
                return ("It was closed and came back as it was, its reads read afresh.\n" + shown.words, nil, back, shown.revision)
            }
            if until == nil, let glass {
                var pane = prior
                pane.glass = glass
                held[key] = pane
                remember(pane)
                await publish(key, moved: true)
                return ("The pane \u{201C}\(pane.title)\u{201D} (\(pane.id)) keeps its face, its reads and its turn; only its glass changed."
                    + Self.glassWords(pane, given: true), nil, nil, revision(of: pane))
            }
            let reads = Self.rebound(prior.reads, to: turn)
            let renewed = reads.filter { prior.reads[$0.key] != $0.value }
            let fresh = try await Self.firstReads(renewed, turn: turn, door: door)
            guard var pane = held[key], pane.instanceID == prior.instanceID else { throw Self.absent(id) }
            if !renewed.isEmpty {
                pane.reads = reads
                pane.results.merge(fresh) { $1 }
                pane.drawnFrom = nil
            }
            pane.shown = UUID().uuidString
            pane.presentingTurn = turn.id
            pane.turn = turn
            pane.preview = preview
            pane.remotes = [:]
            pane.addresses = addresses
            pane.until = until ?? Self.inherited(pane)
            if let glass { pane.glass = glass }
            let waking = pane.quiet || !renewed.isEmpty
            pane.quiet = false
            pane.leaving = false
            pane.published = nil
            pane.publishedFrom = nil
            hold(pane)
            await recompute(key)
            guard let current = held[key], current.instanceID == pane.instanceID else { throw Self.absent(id) }
            let drawn = try Self.drawn(current)
            if waking { await serve(current) }
            await quietIfSettled(current)
            return (Self.words(current, held[key]?.published ?? drawn) + Self.untilWords(current) + Self.glassWords(current, given: glass != nil),
                    nil, nil, revision(of: pane))
        }
        guard face == nil || code == nil else {
            throw Refused(failure: PartCallError(code: "face_or_code",
                message: "Pass face (a fixed face) or code (JavaScript defining function face(input)), not both."), path: "args.code")
        }
        if let refusal = PartFaces.ownPageRefusal(id) { throw Refused(failure: PartCallError(code: "pane_id_refused", message: refusal), path: "args.id") }
        if await pages.catalog?.claims[id] != nil {
            throw Refused(failure: PartCallError(code: "pane_id_kept",
                message: "\(id) is already a kept page or place; a pane takes an id no page holds."), path: "args.id")
        }
        guard keys == nil || keys?.objectValue != nil else {
            throw Refused(failure: PartCallError(code: "bad_packet",
                message: "keys maps each row key to what it does, as a page packet's keys do."), path: "args.keys")
        }
        let declared: [String: LiveFaces.Read]
        do { declared = try Self.bound(try reads.map { try LiveFaces.Read.declaration($0) } ?? [:], to: turn) }
        catch let refused as Refused { throw refused }
        catch { throw Refused(failure: Self.refusal(error).failure, path: "args.reads") }
        let source: Face
        if let code {
            guard !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw Refused(failure: PartCallError(code: "bad_code", message: "code is JavaScript defining function face(input)."), path: "args.code")
            }
            source = .code(code)
        } else if let face {
            if case .failure(let faulted) = PartFace.admitted(face, admitting: true) { throw Refused(failure: faulted.failure, path: "args." + faulted.path) }
            source = .fixed(face)
        } else { throw Self.absent(id) }
        let results = try await Self.firstReads(declared, turn: turn, door: door)
        let shown = UUID().uuidString
        let path = code == nil ? "args.face" : "args.code"
        let projection: Projection
        switch await Self.projected(Pane(id: id, title: id, face: source, keys: keys, reads: declared, results: results, session: session,
                                         shown: shown, presentingTurn: turn.id), tools: tools) {
        case .success(let value): projection = value
        case .failure(let error):
            if error.code == "cancelled" { throw error }
            throw Refused(failure: PartCallError(code: error.code == "bad_face" ? "bad_face" : "face_failed",
                message: "The pane's face did not draw: \(error.message) Nothing was shown."), path: path)
        }
        let computed = projection.face
        let named = title.flatMap { $0.split(whereSeparator: \.isNewline).first }.map { $0.trimmingCharacters(in: .whitespaces) }
        let drawnTitle = computed.objectValue?["title"]?.stringValue
        var pane = Pane(id: id, title: [named, drawnTitle].compactMap { $0 }.first { !$0.isEmpty } ?? id, face: source, keys: keys,
                        reads: declared, results: results, session: session, shown: shown, presentingTurn: turn.id)
        pane.named = named.flatMap { $0.isEmpty ? nil : $0 }
        pane.packet = Self.packet(computed, keys: keys)
        pane.given = reads
        pane.turn = turn
        pane.preview = preview
        pane.addresses = addresses
        pane.faceReads = projection.reads
        pane.drawnFrom = Self.basis(pane)
        pane.glass = glass ?? held[pane.key]?.glass
        if case .failure(let faulted) = PartFace.admitted(computed, admitting: true) {
            throw Refused(failure: code == nil ? faulted.failure : PartCallError(code: faulted.failure.code,
                message: "In the face your code returned: " + faulted.failure.message), path: code == nil ? "args." + faulted.path : path)
        }
        let drawn: PartFace
        do { drawn = try Self.drawn(pane) } catch {
            let failure = Self.refusal(error).failure
            throw Refused(failure: PartCallError(code: failure.code, message: failure.message + " Nothing was shown."), path: path)
        }
        try await checkPresentation()
        pane.until = until ?? Self.inherited(held[pane.key])
        if dry {
            let seen = await admitted(drawn, in: pane)
            let words = "Tried, not shown: nothing is on screen and nothing was kept. Shown, it would answer:\n"
                + Self.words(pane, seen) + Self.untilWords(pane) + Self.glassWords(pane, given: glass != nil)
            return (words, Sight(id: pane.id, face: seen, levers: Self.levers(pane), title: pane.title, words: words, glass: pane.glass), nil, nil)
        }
        gates[pane.key] = nil
        admitting[pane.key] = nil
        hold(pane)
        await publish(pane.key)
        await serve(pane)
        await quietIfSettled(pane)
        return (Self.words(pane, held[pane.key]?.published ?? drawn) + Self.untilWords(pane) + Self.glassWords(pane, given: glass != nil),
                nil, nil, revision(of: pane))
    }

    private func revision(of pane: Pane) -> String? {
        held[pane.key]?.shown == pane.shown ? pane.shown : nil
    }

    static func glassWords(_ pane: Pane, given: Bool) -> String {
        guard given || pane.glass != nil else { return "" }
        guard let own = pane.glass else { return "\nIts glass is the HUD's, as saved: " + GlassLook.said(GlassLook.standing) + "." }
        return "\nIts own glass, over the HUD's as saved: " + GlassLook.said(own.over(GlassLook.standing))
            + ". A re-show with only id and glass changes it in place; glass:\"default\" gives it back the HUD's."
    }

    func act(_ call: PartFace.Call, tap: PartFaces.Tap, engine: NativeAgentEngine) async throws -> FaceActOutcome {
        guard let session = PageFaceKey.paneParts(tap.page)?.session, var pane = held[tap.page] else { throw Self.gone }
        if call.action == Self.setter {
            if let row = call.args["pane_row"]?.stringValue, row == tap.row, let value = call.args["value"] {
                guard Self.setting(pane.packet, row: row, to: JSONValue(value)) != nil else {
                    throw PartCallError(code: "no_control", message: "That row of the pane holds no control now; nothing changed.")
                }
                pane.controls[row] = JSONValue(value)
            } else if let form = call.args["pane_form"]?.stringValue, form == tap.row {
                var values = call.args.mapValues { JSONValue($0) }
                values["pane_form"] = nil
                pane.controls[form] = .object(values)
            } else { throw Self.gone }
            held[tap.page] = pane
            guard let drawn = await recompute(tap.page, moved: true) else { throw Self.gone }
            let committed: [FaceCommittedField]?
            if call.args["pane_row"] != nil {
                committed = drawn.allRows.first { $0.id == tap.row }?.control?.text.map { [FaceCommittedField(id: "value", value: .string($0))] }
            } else {
                committed = call.args.keys.filter { $0 != "pane_form" }.sorted().map { FaceCommittedField(id: $0, value: call.args[$0]) }
            }
            return FaceActOutcome(effects: .known, accepted: true, committed: committed)
        }
        guard tap.decided, tap.row == Self.leverRow, call.args["session"]?.stringValue == session,
              call.args["pane"]?.stringValue == pane.id else { throw Self.gone }
        switch call.action {
        case "pane.send": return try await send(pane, engine: engine)
        case "pane.keep":
            guard keeping.insert(tap.page).inserted else {
                throw PartCallError(code: "keep_underway", message: "This pane is already being kept.")
            }
            defer { keeping.remove(tap.page) }
            return try await keep(pane, tap: tap, engine: engine)
        case "pane.close":
            guard await retire(tap.page, shown: call.args["shown"]?.stringValue ?? "") else {
                throw PartCallError(code: "pane_replaced", message: "The pane was shown again since this Close was drawn, so it stays open.")
            }
            return FaceActOutcome(words: "Closed; its values were not kept.", effects: .known, accepted: true)
        default: throw Self.gone
        }
    }

    @discardableResult
    func retire(_ key: String, shown: String? = nil, remembering: Bool = true) async -> Bool {
        guard shown == nil || held[key]?.shown == shown, let pane = held.removeValue(forKey: key) else { return false }
        gates[key] = nil
        admitting[key] = nil
        pane.expiry?.cancel()
        if remembering, pane.until == .closed { rememberClosed(pane) } else { forgetKept { $0.key == key } }
        listenForEnds()
        await settle { [pages, live] in
            await live.withdraw(page: key)
            await pages.retireTransient(page: key)
        }
        for other in held.values where other.published?.livesRefused == true { await publish(other.key, readmit: true) }
        return true
    }

    func retire(session: String) async {
        for pane in panes(in: session) { await retire(pane.key, remembering: false) }
        forgetKept { $0.session == session }
    }

    func close(session: String, id given: String, checkPresentation: PresentationCheck) async throws -> (words: String, changed: Bool) {
        guard !session.isEmpty else {
            throw PartCallError(code: "no_conversation", message: "This turn has no conversation of its own, so it holds no pane.")
        }
        try await checkPresentation()
        let id = given.trimmingCharacters(in: .whitespacesAndNewlines)
        let closing = id.isEmpty ? panes(in: session) : current(session, id).map { [$0] } ?? []
        let shut = shutKept { $0.session == session && (id.isEmpty || $0.id == id) && held[$0.key] == nil }
        guard !closing.isEmpty || !shut.isEmpty else {
            return (id.isEmpty ? "No pane of yours is open in this conversation, so none was closed; nothing changed."
                : "The pane \(id) is already closed (no pane holds it here); nothing changed.", false)
        }
        for pane in closing { await retire(pane.key) }
        return (Self.closed(closing, shut: shut), true)
    }

    func closeAll(checkPresentation: PresentationCheck) async throws -> (words: String, changed: Bool) {
        try await checkPresentation()
        let closing = held.values.sorted { ($0.session, $0.id) < ($1.session, $1.id) }
        let shut = shutKept { held[$0.key] == nil }
        guard !closing.isEmpty || !shut.isEmpty else { return ("No pane of yours is open in any conversation; nothing changed.", false) }
        for pane in closing { await retire(pane.key) }
        return (Self.closed(closing, shut: shut), true)
    }

    func list(session: String) async throws -> String {
        guard !session.isEmpty else {
            throw PartCallError(code: "no_conversation", message: "This turn has no conversation of its own, so it holds no pane.")
        }
        let open = panes(in: session)
        let closed = await closedPanes(in: session)
        let back = closed.isEmpty ? "" : " " + Self.returnable(closed)
        guard !open.isEmpty else { return "No pane of yours is open in this conversation." + back }
        return "Your panes in this conversation: " + open.map { "\u{201C}\($0.title)\u{201D} (\($0.id))" }.joined(separator: ", ") + "." + back
    }

    func current(_ session: String, _ id: String) -> Pane? { held[PageFaceKey.pane(session, id)] }

    func panes(in session: String) -> [Pane] { held.values.filter { $0.session == session }.sorted { $0.id < $1.id } }

    func pick(_ session: String, _ id: String) throws -> Pane {
        if !id.isEmpty {
            guard let pane = current(session, id) else { throw Self.absent(id) }
            return pane
        }
        let open = panes(in: session)
        guard open.count == 1, let only = open.first else {
            guard !open.isEmpty else { throw Self.absent("") }
            throw Refused(failure: PartCallError(code: "pane_id_required",
                message: "id names which pane: this conversation holds " + open.map(\.id).joined(separator: ", ") + "."), path: "args.id")
        }
        return only
    }

    static func returnable(_ closed: [Kept]) -> String {
        "Closed, and pane.show {view:\"face\", id} with no face brings one back as it was, its reads read afresh: "
            + closed.map(said).joined(separator: ", ") + "."
    }

    static func said(_ kept: Kept) -> String { kept.title.map { "\u{201C}\($0)\u{201D} (\(kept.id))" } ?? kept.id }

    static func closed(_ panes: [Pane], shut: [Kept] = []) -> String {
        let open = panes.isEmpty ? "" : panes.map { "The pane \u{201C}\($0.title)\u{201D} (\($0.id))" }.joined(separator: ", ")
            + (panes.count == 1 ? " is closed; its values were not kept." : " are closed; their values were not kept.")
        let kept = shut.isEmpty ? "" : shut.map(said).joined(separator: ", ")
            + (shut.count == 1 ? ", kept to come back with the HUD, is closed and will not." : ", kept to come back with the HUD, are closed and will not.")
        let back = shut.isEmpty && !panes.contains(where: { $0.until == .closed }) ? ""
            : " pane.show {view:\"face\", id} with no face brings a pane kept until closed back as it was."
        return [open, kept].filter { !$0.isEmpty }.joined(separator: " ") + back
    }

    private func send(_ pane: Pane, engine: NativeAgentEngine) async throws -> FaceActOutcome {
        let read: PartFace
        do { read = try PartFace.decode(pane.packet.objectValue?["face"] ?? .null) } catch { throw Self.refusal(error).failure }
        let values = Self.readings(read)
        let words = "The user sent the pane \"\(pane.title)\" (\(pane.id)). Its values now: "
            + (values.isEmpty ? "none" : values.joined(separator: "; ")) + "."
        let turn = Turn(dataRoot: dataRoot, session: pane.session).with(\.envelope, .personOnMac("mac_ui:pane.send"))
        guard try await engine.interactions.startTurn(words, pane.session, true, turn) else {
            throw PartCallError(code: "send_not_started", message: "The pane's values could not be sent just now; nothing was sent.")
        }
        return FaceActOutcome(words: "Sent.", effects: .known, accepted: true)
    }

    func publish(_ key: String, moved: Bool = false, readmit: Bool = false) async {
        guard let pane = held[key], let drawn = try? shown(pane), moved || readmit || drawn != pane.publishedFrom else { return }
        let gate = admitting[key] ?? LatestRead()
        admitting[key] = gate
        var committed: Pane?
        _ = await gate.readPublishing({ await admitted(drawn, in: pane) }, publishIf: { face in
            guard var current = held[key], current.instanceID == pane.instanceID, current.shown == pane.shown,
                  (try? shown(current)) == drawn, moved || face != current.published else { return false }
            current.published = face
            current.publishedFrom = drawn
            held[key] = current
            committed = current
            return true
        })
        guard let current = committed, let face = current.published else { return }
        await pages.publishTransient(page: key, subject: current.id, version: current.shown, face: face, levers: Self.levers(current),
                                     presentingTurn: current.presentingTurn, leaving: current.leaving, glass: current.glass)
    }

    static func drawn(_ pane: Pane) throws -> PartFace {
        do {
            let face = try PartFace.decode(pane.packet.objectValue?["face"] ?? .null)
            let keys = try PartFace.Keys(packet: keyed(pane.packet, action: setter))
            let bound = try face.bound(to: keys, levers: levers(pane)).binding(reads: pane.faceReads).traced(after: pane.published)
            return PartFace(title: pane.title, line: bound.line, sections: bound.sections, detail: bound.detail, opened: bound.opened, columns: bound.columns)
        } catch { throw refusal(error).failure }
    }

    static func levers(_ pane: Pane) -> [PartFace.Section] {
        let args: [String: PartFace.Value] = ["session": .string(pane.session), "pane": .string(pane.id)]
        let send: [PartFace.Action] = sends(pane)
            ? [.init(id: "pane.send", label: "Send", role: .primary, doors: ["mac"], call: .init("pane.send", args))] : []
        return [.init(id: "pane-controls", style: .note, rows: [.init(id: leverRow, title: pane.title, actions: send + [
            .init(id: "pane.keep", label: "Keep", role: send.isEmpty ? .primary : nil, doors: ["mac"], call: .init("pane.keep", args),
                  unavailable: unkept(pane)?.why),
            .init(id: "pane.close", label: "Close", doors: ["mac"], call: .init("pane.close", args.merging(["shown": .string(pane.shown)]) { _, new in new })),
        ])])]
    }

    static func unkept(_ pane: Pane) -> (code: String, why: String)? {
        if let failure = pane.failure { return ("face_failing", "its face is failing (\(failure)); it is kept once it draws") }
        guard let face = try? PartFace.decode(pane.packet.objectValue?["face"] ?? .null),
              let keys = try? PartFace.Keys(packet: keyed(pane.packet, action: setter)),
              let resolved = try? face.bound(to: keys, levers: []).binding(reads: pane.faceReads) else { return nil }
        guard !resolved.sources.isEmpty else { return nil }
        return ("keep_has_sources", "it shows a file, picture, movie, page or Make piece, which only a live pane holds, so a kept page could not show it")
    }

    static func sends(_ pane: Pane) -> Bool {
        guard let face = try? PartFace.decode(pane.packet.objectValue?["face"] ?? .null) else { return false }
        return !readings(face).isEmpty || !face.asked.isEmpty
    }

    static func absent(_ id: String) -> PartCallError {
        PartCallError(code: "no_pane", message: id.isEmpty ? "No pane of yours is open here."
            : "No pane holds that id in this conversation. A pane exists only after a pane.show of it succeeds; if a show of it was "
                + "refused, its faults are in that call's result. Pass face or code to show one.")
    }

    static let gone = PartCallError(code: "stale_row", message: "This pane changed or closed; nothing changed. Read it again.")

    static func refusal(_ error: any Error) -> Refused {
        if let refused = error as? Refused { return refused }
        return Refused(failure: (error as? PartCallError) ?? PartCallError(code: "bad_face", message: error.localizedDescription), path: nil)
    }
}
