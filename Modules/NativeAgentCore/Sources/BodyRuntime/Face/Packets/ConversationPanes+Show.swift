import DeskCore
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ConversationPanes+Show.swift` | A pane shown (`show`, answering with one `Shown`): what it is a view of (`of`, refused when it cannot be read), a face or code laid over it or standing alone checked, its reads read once through the calling turn, drawn with the settings the view of that id already has (`ConversationPanes+Settings`; `reset` starts them fresh), then put in its place as one showing (`begin`), what the user moved in the meantime fitted to it too; only tried with dry, it is drawn the same way, its sources admitted and answered, and held nowhere here; with only its id an open pane is shown again as it is, a view in Make is opened by its ref with its settings, one that could not come back is tried as it was (its reads read afresh, its addresses admitted afresh by this turn's previews), a new face for a pane that is a piece lays the new design on that piece, and with only id and glass the held pane's glass changes in place, nothing else; a show whose first still the conversation cannot keep, or whose turn is no longer the one to show it, refused with everything as it was |

extension ConversationPanes {
    struct Shown: Sendable {
        let words: String
        var tried: Sight?
        var back: Kept?
        var revision: String?
        var settings = Settings()
        var looked: Looked?
        var pane: Pane?
    }

    func show(session: String, id given: String, title: String?, face: JSONValue?, code: String?, reads: JSONValue?, keys: JSONValue?,
              of: JSONValue? = nil, rests: Bool = false, until: Until? = nil, glass: GlassLook?? = nil, dry: Bool = false, reset: Bool = false, turn: Turn, door: Door?,
              preview: Door? = nil, addresses: Set<String> = [], placed: Bool = false, waking: Kept? = nil,
              piece: Pane? = nil, stood: Bool = false, checkPresentation: PresentationCheck) async throws -> Shown {
        guard !session.isEmpty else {
            throw PartCallError(code: "no_conversation", message: "This turn has no conversation of its own, so no pane opens in it.")
        }
        let named = given.trimmingCharacters(in: .whitespacesAndNewlines)
        var of = of == .null ? nil : of
        let id = named.isEmpty ? of.map(Self.id(of:)) ?? "" : named
        guard !id.isEmpty else {
            throw Refused(failure: PartCallError(code: "pane_id_required",
                message: "id names the pane: a page id of your own that no page holds, such as budget."), path: "args.id")
        }
        if face == nil, code == nil, of == .string("piece:" + id), Self.isView(id, root: dataRoot) { of = nil }
        guard face != nil || code != nil || of != nil else {
            guard reads == nil else {
                throw Refused(failure: PartCallError(code: "reads_without_face", message: "reads feed a face or code; pass them with it, or pass of alone."),
                              path: "args.reads")
            }
            try await checkPresentation()
            let stands: Pane? = if dry { current(session, id) ?? panes(in: session).first { $0.piece?.ref == id } } else { try await opened(session, id) }
            guard let prior = stands else {
                if Self.isView(id, root: dataRoot) {
                    await savingSettings?.value
                    return try await open(Self.shelved(id, root: dataRoot), session: session, id: id, until: until ?? (rests ? .done : .closed), glass: glass,
                                          dry: dry, reset: reset, turn: turn, door: door, preview: preview, placed: placed, rests: rests, checkPresentation: checkPresentation)
                }
                return try await showBack(session: session, id: id, until: until, glass: glass, dry: dry, reset: reset, turn: turn, door: door,
                                          preview: preview, placed: placed, rests: rests, checkPresentation: checkPresentation)
            }
            if until == nil, !dry, !reset, !rests, let glass {
                return try await reglaze(prior, glass: glass, placed: placed, checkPresentation: checkPresentation)
            }
            return try await showAgain(prior, until: until, glass: glass, dry: dry, reset: reset, turn: turn, door: door, preview: preview,
                                       addresses: addresses, placed: placed, rests: rests, checkPresentation: checkPresentation)
        }
        guard face != nil || code != nil || reads == nil else {
            throw Refused(failure: PartCallError(code: "reads_without_face", message: "What of names is read by itself; reads feed a face or code laid over it."),
                          path: "args.reads")
        }
        guard face == nil || code == nil else {
            throw Refused(failure: PartCallError(code: "face_or_code",
                message: "Pass face (a fixed face) or code (JavaScript defining function face(input)), not both."), path: "args.code")
        }
        if waking == nil, !stood, !Self.isPiece(id, root: dataRoot), let refusal = PartFaces.ownPageRefusal(id) { throw Refused(failure: PartCallError(code: "pane_id_refused", message: refusal), path: "args.id") }
        if await pages.catalog?.claims[id] != nil {
            throw Refused(failure: PartCallError(code: "pane_id_kept",
                message: "\(id) is already a kept page or place; a pane takes an id no page holds."), path: "args.id")
        }
        guard keys == nil || keys?.objectValue != nil else {
            throw Refused(failure: PartCallError(code: "bad_packet",
                message: "keys maps each row key to what it does, as a page packet's keys do."), path: "args.keys")
        }
        var subject: Subject?
        if let of { subject = try await self.subject(of) }
        var declared: [String: LiveFaces.Read]
        do {
            var given = try reads.map { try LiveFaces.Read.declaration($0) } ?? [:]
            if subject != nil, given[Subject.name] != nil {
                throw PartCallError(code: "bad_reads", message: "The name of is the read of what the view shows; name this read something else.")
            }
            given[Subject.name] = subject?.read ?? given[Subject.name]
            declared = try Self.bound(given, to: turn)
        }
        catch let refused as Refused { throw refused }
        catch { throw Refused(failure: Self.refusal(error).failure, path: "args.reads") }
        let source: Face
        if let code {
            guard !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw Refused(failure: PartCallError(code: "bad_code", message: "code is JavaScript defining function face(input)."), path: "args.code")
            }
            source = .code(code)
        } else if let face {
            if case .failure(let faulted) = PartFace.admitted(piece.flatMap(Self.whole) ?? face, admitting: true) {
                throw Refused(failure: faulted.failure, path: "args." + faulted.path, repairs: faulted.repairs)
            }
            source = .fixed(face)
        } else { source = .subject }
        let results = try await firstReads(declared, turn: turn, door: door)
        if waking == nil, subject != nil, let first = results[Subject.name], first.value == nil {
            throw Self.refusedSubject("It could not be read: " + (first.error ?? "it gave no answer."))
        }
        subject = subject.map { Self.settled($0, by: results[Subject.name]) }
        if let read = subject?.read, case .place = subject?.thing { declared[Subject.name] = read }
        let trying = Showing(session: session, pane: id, id: UUID().uuidString, turn: turn.id, state: .home, rowed: false)
        let path = code != nil ? "args.code" : face != nil ? "args.face" : "args.of"
        let titled = title.flatMap { PartFace.plain($0).split(whereSeparator: \.isNewline).first }.map { $0.trimmingCharacters(in: .whitespaces) }
        var pane = Pane(title: titled.flatMap { $0.isEmpty ? nil : $0 } ?? id, face: source, keys: keys, reads: declared, results: results,
                        showing: trying)
        pane.named = titled.flatMap { $0.isEmpty ? nil : $0 }
        pane.given = reads
        pane.subject = subject
        pane.piece = piece?.piece
        let first: Projection
        switch await Self.projected(pane, tools: tools) {
        case .success(let value): first = value
        case .failure(let error):
            if error.code == "cancelled" { throw error }
            throw Refused(failure: PartCallError(code: error.code == "bad_face" ? "bad_face" : "face_failed",
                message: "The pane's face did not draw: \(error.message) Nothing was shown."), path: path)
        }
        if face == nil, first.owned == nil, case .failure(let faulted) = PartFace.admitted(first.face, admitting: true) {
            let source = code == nil ? "In the face drawn from what of names: " : "In the face your code returned: "
            throw Refused(failure: PartCallError(code: faulted.failure.code, message: source + faulted.failure.message), path: path)
        }
        do { _ = try Self.drawn(pane.drawing(first)) } catch {
            let failure = Self.refusal(error).failure
            throw Refused(failure: PartCallError(code: failure.code, message: failure.message + " Nothing was shown."), path: path)
        }
        let ref = waking != nil || dry ? nil : piece == nil ? bound(session, id) : reset ? piece?.piece?.ref : nil
        var saved = piece?.controls ?? [:]
        if piece == nil { saved = try await settings(on: ref) }
        let standing = reset ? [:] : (waking?.controls ?? settingsStanding(session, id)).merging(saved) { $1 }
            .merging(owed(on: piece?.piece?.ref ?? ref)) { $1 }
        let settings: Settings
        (pane, settings) = try await settled(pane, first: first, given: standing)
        let drawnTitle = (pane.owned?.title ?? pane.packet.objectValue?["face"]?.objectValue?["title"]?.stringValue).map(PartFace.plain)
        pane.title = [pane.named, drawnTitle].compactMap { $0 }.first { !$0.isEmpty } ?? id
        pane.turn = turn
        pane.preview = preview
        pane.addresses = addresses
        pane.glass = glass ?? held[pane.key]?.glass
        pane.until = until ?? Self.inherited(held[pane.key])
        (pane.watch, pane.taken) = watched(pane.key, placed: placed, rests: rests, waking: waking)
        pane.heard = waking?.heard
        pane.showing = entering(session: session, pane: id, turn: turn, placed: placed, watch: pane.watch, waking: waking)
        let drawn = try Self.drawn(pane)
        if dry { return try await tried(pane, drawn: drawn, settings: settings, glass: glass, checkPresentation: checkPresentation) }
        let begun = try await begin(pane, drawn: drawn, settings: settings, over: reset ? nil : standing, placed: placed, rests: rests, waking: waking, turn: turn,
                                    checkPresentation: checkPresentation)
        if reset, let ref { owing[ref] = nil }
        return await relaid(begun, on: ref, since: saved, drawn: drawn, glass: glass)
    }

    private func tried(_ pane: Pane, drawn: PartFace, settings: Settings, glass: GlassLook??, checkPresentation: PresentationCheck) async throws -> Shown {
        try await checkPresentation()
        let seen = await admitted(drawn, in: pane)
        let words = "I drew this offscreen.\n"
            + Self.words(pane, seen.published ?? drawn) + Self.settingsWords(settings) + Self.untilWords(pane)
            + Self.glassWords(pane, given: glass != nil)
        return Shown(words: words, tried: Sight(id: pane.id, face: seen.published ?? drawn, levers: Self.levers(pane, face: drawn), title: pane.title,
                                                words: words, glass: pane.glass, host: pane.showing.state.host, revision: nil, entry: PaneEntry(pane.id)),
                     settings: settings, looked: Self.looked(seen))
    }

    private func relaid(_ begun: (pane: Pane, settings: Settings), on ref: String?, since read: [String: JSONValue], drawn: PartFace, glass: GlassLook??) async -> Shown {
        guard let ref else { return shown(begun, drawn: drawn, glass: glass) }
        let unlaid = await redesign(begun.pane.showing, on: ref, since: read)
        let answer = shown((holding(begun.pane.showing) ?? begun.pane, begun.settings), drawn: drawn, glass: glass)
        guard let unlaid else { return answer }
        return Shown(words: "It is open here, but the piece \(ref) in Make did not take it and stands as it was: " + unlaid + "\n" + answer.words,
                     revision: answer.revision, settings: answer.settings, looked: answer.looked, pane: answer.pane)
    }

    private func shown(_ begun: (pane: Pane, settings: Settings), drawn: PartFace, glass: GlassLook??) -> Shown {
        let pane = begun.pane
        return Shown(words: Self.words(pane, pane.published ?? drawn) + Self.settingsWords(begun.settings) + Self.untilWords(pane)
                        + Self.glassWords(pane, given: glass != nil),
                     revision: revision(of: pane), settings: begun.settings, looked: Self.looked(pane), pane: pane)
    }

    private func showBack(session: String, id: String, until: Until?, glass: GlassLook??, dry: Bool, reset: Bool, turn: Turn, door: Door?, preview: Door?,
                          placed: Bool, rests: Bool, checkPresentation: PresentationCheck) async throws -> Shown {
        let closed = await closedPanes(in: session)
        guard let back = ((dry ? waiting(in: session) : []) + closed).first(where: { $0.id == id && $0.canShow }) else {
            throw Self.absent(id)
        }
        var look = glass
        if look == nil, let own = back.glass { look = own }
        var shown = try await show(session: session, id: id, title: back.title, face: back.face, code: back.code, reads: back.reads,
                                   keys: back.keys, of: back.of, rests: rests, until: until ?? back.stays, glass: look, dry: dry, reset: reset, turn: turn, door: door,
                                   preview: preview, placed: placed, stood: true, checkPresentation: checkPresentation)
        guard !dry else { return shown }
        shown = Shown(words: "It was closed and came back as it was, its reads read afresh.\n" + shown.words, back: back,
                      revision: shown.revision, settings: shown.settings, looked: shown.looked, pane: shown.pane)
        return shown
    }

    private func reglaze(_ prior: Pane, glass: GlassLook?, placed: Bool, checkPresentation: PresentationCheck) async throws -> Shown {
        try await checkPresentation()
        guard let stood = holding(prior.showing)?.showing else { throw Self.replaced }
        if placed { change(stood, to: .out(host)) }
        guard var pane = holding(stood) else { throw Self.replaced }
        if placed { pane.watch = false }
        pane.glass = glass
        held[pane.key] = pane
        remember(pane)
        await publish(pane.showing, moved: true)
        return Shown(words: "The pane \u{201C}\(pane.title)\u{201D} (\(pane.id)) keeps its face, its reads and its turn; only its glass changed."
                        + Self.glassWords(pane, given: true), revision: revision(of: pane), pane: holding(pane.showing) ?? pane)
    }

    private func showAgain(_ prior: Pane, until: Until?, glass: GlassLook??, dry: Bool, reset: Bool, turn: Turn, door: Door?, preview: Door?,
                           addresses: Set<String>, placed: Bool, rests: Bool, checkPresentation: PresentationCheck) async throws -> Shown {
        let reads = Self.rebound(prior.reads, to: turn)
        let renewed = reads.filter { prior.reads[$0.key] != $0.value }
        let fresh = try await firstReads(renewed, turn: turn, door: door)
        let saved = try await settings(on: reset ? prior.piece?.ref : nil)
        guard var pane = holding(prior.showing) else { throw Self.absent(prior.id) }
        if !renewed.isEmpty {
            pane.reads = reads
            pane.results.merge(fresh) { $1 }
            pane.drawnFrom = nil
        }
        if reset { pane.controls = [:] }
        let standing = pane.controls
        (pane.watch, pane.taken) = watched(pane.key, placed: placed, rests: rests, waking: nil)
        pane.heard = nil
        pane.showing = entering(session: pane.session, pane: pane.id, turn: turn, placed: placed, watch: pane.watch)
        pane.ended = nil
        pane.turn = turn
        pane.preview = preview
        pane.remotes = [:]
        pane.addresses = addresses
        pane.until = until ?? Self.inherited(pane)
        if let glass { pane.glass = glass }
        pane.leaving = false
        pane.published = nil
        pane.publishedFrom = nil
        let basis = Self.basis(pane)
        let projected = await Self.projected(pane, tools: tools)
        if case .failure(let error) = projected, error.code == "cancelled" { throw error }
        pane.take(projected, from: basis)
        let drawn = try Self.drawn(pane)
        if dry { return try await tried(pane, drawn: drawn, settings: Settings(), glass: glass, checkPresentation: checkPresentation) }
        let begun = try await begin(pane, drawn: drawn, settings: Settings(), after: prior.showing, over: reset ? nil : standing, placed: placed, rests: rests,
                                    turn: turn, checkPresentation: checkPresentation)
        if reset, let ref = pane.piece?.ref { owing[ref] = nil }
        return await relaid(begun, on: reset ? pane.piece?.ref : nil, since: saved, drawn: drawn, glass: glass)
    }

    private func begin(_ given: Pane, drawn: PartFace, settings settled: Settings, after prior: Showing? = nil, over standing: [String: JSONValue]?,
                       placed: Bool, rests: Bool, waking: Kept? = nil, turn: Turn,
                       checkPresentation: PresentationCheck) async throws -> (pane: Pane, settings: Settings) {
        var pane = await admitted(drawn, in: given)
        var settings = settled
        let first = waking == nil && pane.showing.rowed
        do {
            if first {
                draw(pane)
                if let fault = await saved(pane.showing) {
                    throw PartCallError(code: "view_not_saved", message: "The conversation could not keep this view (\(fault)), so it was not shown.")
                }
            }
            try await checkPresentation()
            try Task.checkCancellation()
            if let waking, !keeps(waking) { throw Withdrawn() }
            if let prior, holding(prior) == nil { throw Self.replaced }
            if let standing, let now = held[pane.key]?.controls { Self.follow(now, since: standing, in: &pane, settings: &settings) }
        } catch {
            if first { await deleteStill(pane.showing) }
            throw error
        }
        (pane.watch, pane.taken) = watched(pane.key, placed: placed, rests: rests, waking: waking)
        pane.showing.state = place(of: pane.showing, placed: placed, watch: pane.watch, waking: waking)
        (pane.published, pane.publishedFrom, pane.line) = (nil, nil, nil)
        pane.pointed = held[pane.key]?.pointed
        if standing == nil { pane.hands = [:] } else if let now = held[pane.key] {
            pane.hands = Self.hands(now.hands, on: now.controls, still: pane.controls)
        } else {
            let kept = waking ?? keptPanes().first { $0.key == pane.key }
            pane.hands = Self.hands(kept?.hands ?? [:], on: kept?.controls ?? [:], still: pane.controls)
        }
        hold(pane)
        if pane.piece != nil { followPieces() }
        await recompute(pane.showing, moved: true)
        await serve(pane)
        if first { turn.shownViews?.add(.init(showing: pane.showing, view: pane.view, panes: self)) }
        await settleOlder(in: pane.session)
        return (holding(pane.showing) ?? pane, settings)
    }
}
