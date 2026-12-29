import DeskCore
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ConversationPanes.swift` | `ConversationPanes`: the live faces a conversation holds as panes (shown by `ConversationPanes+Show`), each by its id under its own page key (a fixed face, whose compositions' binds draw again from its reads' answers, or code whose face(input) is drawn again from the controls the user moves and its reads' answers), read once through the calling turn; the user's press on one of its controls (the value stands, and the answer says when the view broke with it), Send (drawn only on a face holding a control or an ask), Close (bound to the presentation it was drawn on, and refused, the pane left open, when the pane held then is a newer show; a taken-out one put back in its conversation, else ended where it stands), Take out (drawn while it is in its conversation), Close alone once it is over, Keep until it is a piece in Make (`ConversationPanes+Keep`), drawn unavailable, saying why in place, while its face fails or it follows one turn, by the same one calculation the words and the act use, its own glass look over the HUD's (published with the pane), the sessions answering now (which hold their asks), each published with the host it is out to, if any, and only for the showing it was drawn for, one pane or every pane closed (a pane not open closes with nothing changed, said already closed; one that could not come back is let go), the pane a call names, the pieces a close leaves in Make named with how each opens again, and each published face's sources admitted in one step and settled as the latest read of its own presentation (an older admission never publishes over a newer show), admitted again when another pane's close frees a live slot |

public actor ConversationPanes {
    enum Face: Sendable, Equatable {
        case fixed(JSONValue)
        case code(String)
        case subject
    }

    struct Pane: Sendable {
        var title: String
        var named: String?
        var face: Face
        var keys: JSONValue?
        var reads: [String: LiveFaces.Read]
        var given: JSONValue?
        var controls: [String: JSONValue] = [:]
        var hands: [String: String] = [:]
        var results: [String: LiveFaces.Outcome] = [:]
        var packet: JSONValue = .null
        var faceReads: PartFace.Value?
        var drawnFrom: JSONValue?
        var failure: String?
        var stood: Projection?
        var moved: String?
        var published: PartFace?
        var publishedFrom: PartFace?
        var grants: [String: ResourceGrant] = [:]
        var turn: Turn?
        var piece: Piece?
        var preview: Door?
        var remotes: [String: PartFace.Seen] = [:]
        var addresses: Set<String> = []
        var showing: Showing
        var until: Until = .done
        var subject: Subject?
        var owned: PartFace?
        var line: ViewLine?
        var heard: Heard?
        var told: (line: ViewLine, sentBack: PartFace.Tone?)?
        var watch = false
        var taken = false
        var expiry: Task<Void, Never>?
        var leaving = false
        var ended: Date?
        var glass: GlassLook?
        var pointed: String?
        var id: String { showing.pane }
        var session: String { showing.session }
        var key: String { showing.key }
        var follows: String? { reads.values.first { TurnRecord.names($0.action) }?.args["turn"]?.stringValue }
        var keeps: Bool {
            if case .at = until { return false }
            return follows == nil
        }
        var view: ShownView { ShownView(pane: id, showing: showing.id, title: NativeAgentSecretRedactor.maskFaceText(title)) }
    }

    struct Refused: Error {
        let failure: PartCallError
        let path: String?
        var repairs: [JSONValue] = []
    }

    typealias Door = @Sendable (PartFace.Call) async throws -> JSONValue
    typealias PresentationCheck = @MainActor @Sendable () async throws -> Void

    static let setter = "pane.set"
    static let leverRow = "pane:controls"
    static let acts: Set<String> = [setter, PartFace.About.action, "pane.send", "pane.keep", "pane.out", "pane.close"]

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
    var desktop = false
    var stills: [StillKey: ViewDrawing] = [:]
    var owed: [StillKey: Owed] = [:]
    var archiving: Set<String> = []
    var saving: Task<Void, Never>?
    var waking: [WakeKey: Task<String?, Never>] = [:]
    var settingsOwed: Set<String> = []
    var savingSettings: Task<Void, Never>?
    var owing: [String: Owing] = [:]
    var keeping: Set<String> = []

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

    func revision(of pane: Pane) -> String? { holding(pane.showing).map(\.showing.id) }

    static func glassWords(_ pane: Pane, given: Bool) -> String {
        guard given || pane.glass != nil else { return "" }
        guard let own = pane.glass else { return "\nIts glass is the HUD's, as saved: " + GlassLook.said(GlassLook.standing) + "." }
        return "\nIts own glass, over the HUD's as saved: " + GlassLook.said(own.over(GlassLook.standing))
            + ". A re-show with only id and glass changes it in place; glass:\"default\" gives it back the HUD's."
    }

    func act(_ call: PartFace.Call, tap: PartFaces.Tap, engine: NativeAgentEngine) async throws -> FaceActOutcome {
        guard let session = PageFaceKey.paneParts(tap.page)?.session, var pane = held[tap.page] else { throw Self.gone }
        if call.action == Self.setter {
            guard tap.showing == pane.showing.id else { throw Self.replaced }
            guard pane.piece?.follows != false else { throw Self.earlier }
            if let row = call.args["pane_row"]?.stringValue, row == tap.row, let value = call.args["value"] {
                guard Self.hasControl(row, in: pane.packet) else {
                    throw PartCallError(code: "no_control", message: "That row of the pane holds no control now; nothing changed.")
                }
                pane.controls[row] = JSONValue(value)
            } else if let form = call.args["pane_form"]?.stringValue, form == tap.row {
                guard let block = pane.packet.objectValue?["face"]?.objectValue?["sections"]?.arrayValue?
                    .compactMap({ $0.objectValue?["block"]?.objectValue })
                    .first(where: { $0["kind"] == .string("form") && $0["key"] == .string(form) }) else { throw Self.gone }
                try tap.checkFormRevision(block["revision"]?.stringValue)
                var values = call.args.mapValues { JSONValue($0) }
                values["pane_form"] = nil
                pane.controls[form] = .object(values)
            } else { throw Self.gone }
            guard pane.showing.state.live else { throw Self.gone }
            pane.moved = tap.row
            pane.hands[tap.row] = "owner"
            owe(pane.controls.filter { $0.key == tap.row }, by: "owner", on: pane.piece?.ref)
            held[tap.page] = pane
            keepSettings(of: pane)
            guard let drawn = await recompute(pane.showing, moved: true) else { throw Self.gone }
            let committed: [FaceCommittedField]?
            if call.args["pane_row"] != nil {
                committed = drawn.allRows.first { $0.id == tap.row }?.control.flatMap { control in
                    control.text.map(PartFace.Value.string) ?? control.number.map { PartFace.Value.double($0.value) }
                }.map { [FaceCommittedField(id: "value", value: $0)] }
            } else {
                committed = call.args.keys.filter { $0 != "pane_form" }.sorted().map { FaceCommittedField(id: $0, value: call.args[$0]) }
            }
            let unsaved = await self.unsaved(tap.row, on: pane.piece?.ref).map { "It is set here but not saved in Make: " + $0 }
            return FaceActOutcome(words: unsaved ?? holding(pane.showing)?.failure.map { "Set, and the view broke with it: " + $0 },
                                  effects: .known, accepted: true, committed: committed)
        }
        if call.action == PartFace.About.action {
            guard pane.showing.state.live else { throw Self.gone }
            guard call.args["shown"]?.stringValue == pane.showing.id else { throw Self.replaced }
            pane.pointed = call.args["about"]?.stringValue
            held[tap.page] = pane
            return FaceActOutcome(effects: .known, accepted: true)
        }
        guard tap.decided, tap.row == Self.leverRow, call.args["session"]?.stringValue == session,
              call.args["pane"]?.stringValue == pane.id else { throw Self.gone }
        guard let shown = call.args["shown"]?.stringValue, shown == pane.showing.id else { throw Self.replaced }
        guard pane.showing.state.live || call.action == "pane.close" else { throw Self.gone }
        switch call.action {
        case "pane.send": return try await send(pane, holding: tap.inHand, engine: engine)
        case "pane.keep":
            return FaceActOutcome(words: try await keep(pane).words, effects: .known, accepted: true)
        case "pane.out":
            guard await move(pane.showing, to: .out(host), taken: true) else { throw Self.replaced }
            return FaceActOutcome(words: "Taken out; Close puts it back.", effects: .known, accepted: true)
        case "pane.close":
            guard await shut(pane.showing) else { throw Self.replaced }
            return FaceActOutcome(words: pane.showing.putsBack ? "Back in the conversation." : pane.showing.rowed
                ? "Closed; its last drawing stays." : pane.piece != nil ? "Closed; it is in Make as it stands." : "Closed; its values were not kept.", effects: .known, accepted: true)
        default: throw Self.gone
        }
    }

    func close(session: String, id given: String, checkPresentation: PresentationCheck) async throws -> (words: String, changed: Bool, back: [String]) {
        guard !session.isEmpty else {
            throw PartCallError(code: "no_conversation", message: "This turn has no conversation of its own, so it holds no pane.")
        }
        try await checkPresentation()
        let id = given.trimmingCharacters(in: .whitespacesAndNewlines)
        let closing = id.isEmpty ? panes(in: session) : current(session, id).map { [$0] } ?? []
        let shut = shutKept { $0.session == session && (id.isEmpty || $0.id == id) && held[$0.key] == nil }
        let freed = id.isEmpty ? [] : forgetKept { $0.session == session && $0.id == id && $0.fault != nil }
        if !shut.isEmpty || !freed.isEmpty { tellSettled(session) }
        guard freed.isEmpty else {
            return (Self.said(freed[0]) + ", which could not come back, is let go; nothing of it is kept but its last drawing in the conversation.", true, [])
        }
        guard !closing.isEmpty || !shut.isEmpty else {
            return (id.isEmpty ? "No pane of yours is open in this conversation, so none was closed; nothing changed."
                : "The pane \(id) is already closed (no pane holds it here); nothing changed.", false, [])
        }
        for pane in closing { await self.shut(pane.showing) }
        return (Self.closed(closing, shut: shut), true, closing.filter(\.showing.putsBack).map(\.key))
    }

    func closeAll(checkPresentation: PresentationCheck) async throws -> (words: String, changed: Bool, back: [String]) {
        try await checkPresentation()
        let closing = held.values.filter { $0.session != Self.shelf }.sorted { ($0.session, $0.id) < ($1.session, $1.id) }
        let shut = shutKept { held[$0.key] == nil }
        for session in Set(shut.map(\.session)) { tellSettled(session) }
        guard !closing.isEmpty || !shut.isEmpty else { return ("No pane of yours is open in any conversation; nothing changed.", false, []) }
        for pane in closing { await self.shut(pane.showing) }
        return (Self.closed(closing, shut: shut), true, closing.filter(\.showing.putsBack).map(\.key))
    }

    func list(session: String) async throws -> String {
        guard !session.isEmpty else {
            throw PartCallError(code: "no_conversation", message: "This turn has no conversation of its own, so it holds no pane.")
        }
        let open = panes(in: session).map { (id: $0.id, title: $0.title) } + waiting(in: session).map { (id: $0.id, title: $0.title ?? $0.id) }
        let closed = await closedPanes(in: session)
        let back = closed.isEmpty ? "" : " " + Self.returnable(closed)
        guard !open.isEmpty else { return "No pane of yours is open in this conversation." + back }
        return "Your panes in this conversation: " + open.map { "\u{201C}\($0.title)\u{201D} (\($0.id))" }.joined(separator: ", ") + "." + back
    }

    func current(_ session: String, _ id: String) -> Pane? { held[PageFaceKey.pane(session, id)] }

    func panes(in session: String) -> [Pane] { held.values.filter { $0.session == session }.sorted { $0.id < $1.id } }

    func opened(_ session: String, _ id: String) async throws -> Pane? {
        if let pane = current(session, id) ?? panes(in: session).first(where: { $0.piece?.ref == id }) { return pane }
        guard let kept = waiting(in: session).first(where: { $0.id == id || $0.piece == id }) else { return nil }
        let woken = await wake(kept)
        guard let pane = current(session, kept.id) else { return nil }
        guard pane.showing.id == woken else { throw Self.replaced }
        return pane
    }

    func pick(_ session: String, _ given: String) async throws -> Pane {
        var id = given
        if id.isEmpty {
            let open = panes(in: session).map(\.id) + waiting(in: session).map(\.id)
            guard let first = open.first else { throw Self.absent("") }
            guard open.count == 1 else {
                throw Refused(failure: PartCallError(code: "pane_id_required",
                    message: "id names which pane: this conversation holds " + open.sorted().joined(separator: ", ") + "."), path: "args.id")
            }
            id = first
        }
        guard let pane = try await opened(session, id) else { throw Self.absent(id) }
        return pane
    }

    static func returnable(_ closed: [Kept]) -> String {
        "Closed, and pane.show {view:\"face\", id} with no face brings one back as it was, its settings kept and its reads read afresh: "
            + closed.map { said($0) + ($0.fault.map { " (it could not come back by itself: \($0) pane.hide {id} lets it go)" } ?? "") }
                .joined(separator: ", ") + "."
    }

    static func said(_ kept: Kept) -> String { kept.title.map { "\u{201C}\($0)\u{201D} (\(kept.id))" } ?? kept.id }

    static func closed(_ panes: [Pane], shut: [Kept] = []) -> String {
        let named = { (panes: [Pane]) in panes.map { "The pane \u{201C}\($0.title)\u{201D} (\($0.id))" }.joined(separator: ", ") }
        let back = panes.filter(\.showing.putsBack), ended = panes.filter { !$0.showing.putsBack }
        let open = [back.isEmpty ? "" : named(back) + (back.count == 1 ? " is" : " are") + " back in the conversation, live.",
                    ended.isEmpty ? "" : named(ended) + (ended.count == 1 ? " is" : " are") + " closed; "
                        + (ended.contains(where: \.showing.rowed) ? "the last drawing stays." : ended.allSatisfy { $0.piece != nil } ? "what was set is in Make." : "the values were not kept.")]
            .filter { !$0.isEmpty }.joined(separator: " ")
        let kept = shut.isEmpty ? "" : shut.map(said).joined(separator: ", ")
            + (shut.count == 1 ? ", waiting to come back, is closed." : ", waiting to come back, are closed.")
        let pieces = ended.compactMap { $0.piece?.ref } + shut.compactMap(\.piece)
        let again = pieces.isEmpty ? "" : " Still in Make: " + pieces.map { "pane.show {view:\"face\", id:\"\($0)\"}" }.joined(separator: ", ")
            + (pieces.count == 1 ? " opens it again." : " open them again.")
        return [open, kept].filter { !$0.isEmpty }.joined(separator: " ") + again
    }

    private func send(_ pane: Pane, holding inHand: InHand?, engine: NativeAgentEngine) async throws -> FaceActOutcome {
        let read: PartFace
        do { read = try PartFace.decode(pane.packet.objectValue?["face"] ?? .null) } catch { throw Self.refusal(error).failure }
        let values = Self.readings(read)
        let words = "The user sent the pane \"\(pane.title)\" (\(pane.id)). Its values now: "
            + (values.isEmpty ? "none" : values.joined(separator: "; ")) + "."
        let turn = Turn(dataRoot: dataRoot, session: pane.session).with(\.envelope, .personOnMac("mac_ui:pane.send"))
        guard try await engine.interactions.startTurn(words, pane.session, true, turn, inHand: await engine.told(inHand, in: pane.session)) else {
            throw PartCallError(code: "send_not_started", message: "The pane's values could not be sent just now; nothing was sent.")
        }
        return FaceActOutcome(words: "Sent.", effects: .known, accepted: true)
    }

    func publish(_ showing: Showing, moved: Bool = false, readmit: Bool = false) async {
        let key = showing.key
        guard let pane = holding(showing), let drawn = try? shown(pane) else { return }
        let line = Self.line(pane, drawn, at: Date())
        guard moved || readmit && pane.showing.state.live || drawn != pane.publishedFrom || line != pane.line else { return }
        let gate = admitting[key] ?? LatestRead()
        admitting[key] = gate
        var committed: Pane?
        _ = await gate.readPublishing({
            let seen = await admitted(drawn, in: pane)
            keepAdmitted(seen)
            return seen
        }, publishIf: { seen in
            guard var current = holding(showing), (try? shown(current)) == drawn,
                  moved || seen.published != current.published || line != current.line else { return false }
            if let name = current.pointed, seen.published?.holds(about: name) != true { current.pointed = nil }
            current.published = seen.published
            current.publishedFrom = drawn
            current.line = line
            held[key] = current
            committed = current
            return true
        })
        guard let current = committed, let face = current.published else { return }
        draw(current)
        await pages.publishTransient(page: key, subject: current.id, version: showing.id, face: face, levers: Self.levers(current),
                                     presentingTurn: current.showing.turn, leaving: current.leaving, glass: current.glass,
                                     host: current.showing.state.host, line: line)
        guard holding(showing) == nil else { return await turned(showing) }
        await pages.retireTransient(page: key, version: showing.id)
        if let newer = held[key] { await publish(newer.showing, moved: true) }
    }

    static func drawn(_ pane: Pane) throws -> PartFace {
        if var owned = pane.owned {
            owned = PartFace(title: pane.title, line: owned.line, tone: owned.tone, sections: owned.sections, detail: owned.detail, columns: owned.columns)
            return owned
        }
        do {
            let face = try PartFace.decode(pane.packet.objectValue?["face"] ?? .null)
            let keys = try PartFace.Keys(packet: keyed(pane.packet, action: setter, showing: pane.showing.id))
            let bound = try face.bound(to: keys, levers: levers(pane, face: face)).binding(reads: pane.faceReads).traced(after: pane.published)
            var drawn = PartFace(title: pane.title, line: bound.line, tone: bound.tone, sections: bound.sections, detail: bound.detail, opened: bound.opened, columns: bound.columns)
            drawn.named = bound.named?.filter { $0.field == "line" }
            return drawn
        } catch { throw refusal(error).failure }
    }

    static func levers(_ pane: Pane, face: PartFace? = nil) -> [PartFace.Section] {
        guard pane.session != shelf else { return [] }
        let args: [String: PartFace.Value] = ["session": .string(pane.session), "pane": .string(pane.id), "shown": .string(pane.showing.id)]
        let close = PartFace.Action(id: "pane.close", label: "Close", doors: ["mac"], call: .init("pane.close", args))
        guard pane.showing.state.live else {
            return [.init(id: "pane-controls", style: .note, rows: [.init(id: leverRow, title: pane.title, actions: [close])])]
        }
        let send: [PartFace.Action] = sends(pane, face: face)
            ? [.init(id: "pane.send", label: "Send", role: .primary, doors: ["mac"], call: .init("pane.send", args))] : []
        let keep: [PartFace.Action] = pane.piece != nil ? []
            : [.init(id: "pane.keep", label: "Keep", role: send.isEmpty ? .primary : nil, doors: ["mac"], call: .init("pane.keep", args),
                     unavailable: unkept(pane)?.why)]
        return [.init(id: "pane-controls", style: .note, rows: [.init(id: leverRow, title: pane.title, actions: send + keep + (pane.showing.state == .home && pane.showing.rowed || pane.showing.state.host == .card ? [.init(id: "pane.out", label: "Take out", doors: ["mac"], call: .init("pane.out", args))] : []) + [close])])]
    }

    static func unkept(_ pane: Pane) -> (code: String, why: String)? {
        if pane.subject != nil { return ("keep_is_a_view", "it is a view of something that is kept where it lives") }
        if let failure = pane.failure { return ("face_failing", "its face is failing (\(failure)); it is kept once it draws") }
        guard pane.reads.values.contains(where: { TurnRecord.names($0.action) }) else { return nil }
        return ("follows_a_turn", "it follows one turn, which ends")
    }

    static func sends(_ pane: Pane, face: PartFace? = nil) -> Bool {
        guard let face = face ?? (try? PartFace.decode(pane.packet.objectValue?["face"] ?? .null)) else { return false }
        return face.sections.contains { section in
            if section.allRows.contains(where: { $0.control != nil }) { return true }
            guard let block = section.block, block.kind == "form" else { return false }
            return block.fields?.contains { $0.kind != "secret" } == true
        } || !face.asked.isEmpty
    }

    static func absent(_ id: String) -> PartCallError {
        PartCallError(code: "no_pane", message: id.isEmpty ? "No pane of yours is open here."
            : "No pane holds that id in this conversation. A pane exists only after a pane.show of it succeeds; if a show of it was "
                + "refused, its faults are in that call's result. Pass face or code to show one.")
    }

    static let gone = PartCallError(code: "stale_row", message: "This pane changed or closed; nothing changed.")
    static let replaced = PartCallError(code: "pane_replaced", message: "This pane was shown again after you saw it; nothing changed. Look again.")

    static func refusal(_ error: any Error) -> Refused {
        if let refused = error as? Refused { return refused }
        return Refused(failure: (error as? PartCallError) ?? PartCallError(code: "bad_face", message: error.localizedDescription), path: nil)
    }
}
