import DeskCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ConversationPanes+Piece.swift` | A view that is a piece in Make, live wherever it is open: its declaration and its elements read from the shelf at one version (`shelved`), the pane made of them, a newer version taken into every pane that holds the piece with a setting still being saved left as the user has it, a setting moved in a pane owed to the piece itself from that moment (`owing`) and laid on it as that one element's change whether the pane stays open or not (one write at a time and the newest value only, one that failed said where it was moved), the piece standing for Make and the phone under a conversation of its own (`stand`, the newest version live, an earlier one as it was), one version drawn by itself and read as rows for a file (`tabled`), and a piece that is gone let go of |

extension ConversationPanes {
    static let shelf = PageFaceKey.shelf

    struct Piece: Sendable {
        let ref: String
        var version: Int
        var view: [String: PartFace.Value]
        var parts: [BoardDocument.Element]
        var follows = true

        var contents: JSONValue { .array(parts.map { JSONValue(PartFace.Value.object($0.fields)) }) }
    }

    struct Owing: Sendable {
        struct Edit: Sendable {
            let value: JSONValue
            let hand: String
            let made = UUID()
        }

        var edits: [String: Edit] = [:]
        var due = false
        var fault: String?
    }

    struct Shelved: Sendable {
        let ref: String
        let version: Int
        let newest: Bool
        let title: String
        let document: BoardDocument
    }

    static let earlier = PartCallError(code: "earlier_version", message: "This is an earlier version, shown as it was. Open the newest to change it.")

    @concurrent static func shelved(_ ref: String, version number: Int? = nil, root: URL) async throws -> Shelved {
        let studio = MakeStudio(dataRoot: root)
        guard MakeStudio.isRef(ref), let meta = try studio.readMeta(ref), let newest = meta.versions.last else {
            throw PartCallError(code: "piece_gone", message: "It is no longer in Make.")
        }
        guard let version = number.map(meta.made) ?? newest else {
            throw PartCallError(code: "piece_gone", message: "Make no longer has version \(number ?? 0) of it.")
        }
        let document = try studio.board(ref, version)
        guard MakeStudio.fileType(studio.url(ref, version)) == BoardDocument.viewType, document.view != nil else {
            throw PartCallError(code: "not_a_view", message: "\(ref) is not a view.")
        }
        if let fault = document.viewFault { throw PartCallError(code: "bad_view", message: "This piece does not draw: " + fault) }
        return Shelved(ref: ref, version: version.n, newest: version.n == newest.n, title: studio.described(meta, version).name, document: document)
    }

    static func isPiece(_ ref: String, root: URL) -> Bool {
        ref != MakeStudio.tableRef && MakeStudio.isRef(ref) && (try? MakeStudio(dataRoot: root).readMeta(ref)) != nil
    }

    static func isView(_ ref: String, root: URL) -> Bool {
        let studio = MakeStudio(dataRoot: root)
        guard MakeStudio.isRef(ref), let version = (try? studio.readMeta(ref))?.versions.last else { return false }
        return MakeStudio.fileType(studio.url(ref, version)) == BoardDocument.viewType
    }

    static func pane(of shelved: Shelved, showing: Showing, turn: Turn) throws -> Pane {
        let view = shelved.document.view ?? [:], fields = view.mapValues { JSONValue($0) }
        let face: Face = if let code = fields["code"]?.stringValue { .code(code) } else { .fixed(fields["face"] ?? .null) }
        let given = fields["reads"].flatMap { $0 == .null ? nil : $0 }
        var pane = Pane(title: shelved.title, face: face, keys: fields["keys"].flatMap { $0 == .null ? nil : $0 },
                        reads: try bound(given.map { try LiveFaces.Read.declaration($0) } ?? [:], to: turn), showing: showing)
        pane.named = fields["title"]?.stringValue ?? shelved.title
        pane.given = given
        pane.turn = turn
        if let look = try AppToolExecutor.glass(fields["glass"]) { pane.glass = look }
        var addresses = fields["addresses"]?.arrayValue?.compactMap(\.stringValue) ?? []
        pane.controls = values(shelved.document.elements.filter { $0.type == "setting" })
        pane.piece = piece(shelved)
        if let drawn = whole(pane), let read = try? PartFace.decode(drawn) { addresses += read.sources.filter { $0.hasPrefix("http") } }
        pane.addresses = Set(addresses)
        return pane
    }

    private static func piece(_ shelved: Shelved) -> Piece {
        Piece(ref: shelved.ref, version: shelved.version, view: shelved.document.view ?? [:],
              parts: shelved.document.elements.filter { $0.type != "setting" }, follows: shelved.newest)
    }

    static func whole(_ pane: Pane) -> JSONValue? {
        guard case .fixed(let face) = pane.face else { return nil }
        return pane.piece.map { laid($0.parts, on: face) } ?? face
    }

    static func keepWords(_ pane: Pane) -> String {
        if let piece = pane.piece { return "Make \(piece.ref) · piece.put {ref, id, value}" }
        if let unkept = unkept(pane) { return "Keep unavailable because " + unkept.why }
        return "Keep in Make with make.add {pane:\"\(pane.id)\"}"
    }

    func piece(of kept: Kept) async throws -> Shelved? {
        guard let ref = kept.piece else { return nil }
        do { return try await Self.shelved(ref, root: dataRoot) }
        catch let failure as PartCallError where failure.code == "piece_gone" { return nil }
    }

    func bound(_ session: String, _ id: String) -> String? {
        held[PageFaceKey.pane(session, id)]?.piece?.ref ?? waiting(in: session).first { $0.id == id }?.piece ?? (Self.isView(id, root: dataRoot) ? id : nil)
    }

    func settings(on ref: String?) async throws -> [String: JSONValue] {
        guard let ref else { return [:] }
        await savingSettings?.value
        do { return try await Self.values(Self.shelved(ref, root: dataRoot).document.elements.filter { $0.type == "setting" }) }
        catch let failure as PartCallError where failure.code == "piece_gone" { return [:] }
    }

    func owed(on ref: String?) -> [String: JSONValue] { ref.flatMap { owing[$0] }?.edits.mapValues(\.value) ?? [:] }

    func open(_ piece: Shelved, session: String, id: String, until: Until? = .closed, glass: GlassLook?? = nil, dry: Bool = false, reset: Bool = false, turn: Turn,
              door: Door?, preview: Door? = nil, placed: Bool = false, rests: Bool = false, waking: Kept? = nil,
              checkPresentation: PresentationCheck) async throws -> Shown {
        let stands = try Self.pane(of: piece, showing: Showing(session: session, pane: id, id: "", turn: turn.id, state: .home, rowed: false), turn: turn)
        let (face, code): (JSONValue?, String?) = switch stands.face {
        case .fixed(let face): (face, nil)
        case .code(let code): (nil, code)
        case .subject: (nil, nil)
        }
        var look = glass
        if look == nil, let own = stands.glass { look = own }
        return try await show(session: session, id: id, title: stands.named, face: face, code: code, reads: stands.given, keys: stands.keys,
                              rests: rests, until: until, glass: look, dry: dry, reset: reset, turn: turn, door: door, preview: preview,
                              addresses: stands.addresses, placed: placed, waking: waking, piece: stands, checkPresentation: checkPresentation)
    }

    static func values(_ elements: [BoardDocument.Element]) -> [String: JSONValue] {
        var values: [String: JSONValue] = [:]
        for element in elements {
            if element.type == "mark" { values[element.id] = .bool(element.fields["crossed"] == .bool(true)) }
            else if let value = element.fields["value"], value != .null { values[element.id] = JSONValue(value) }
        }
        return values
    }

    func take(_ shelved: Shelved, into pane: inout Pane) throws {
        let fresh = try Self.pane(of: shelved, showing: pane.showing, turn: pane.turn ?? Turn(root: dataRoot, session: pane.session))
        if pane.piece?.view != fresh.piece?.view {
            let prior = pane.reads
            (pane.face, pane.keys, pane.title, pane.named) = (fresh.face, fresh.keys, fresh.title, fresh.named)
            (pane.reads, pane.given) = (fresh.reads, fresh.given)
            pane.glass = fresh.glass ?? pane.glass
            pane.addresses.formUnion(fresh.addresses)
            pane.results = pane.results.filter { fresh.reads[$0.key] != nil && fresh.reads[$0.key] == prior[$0.key] }
        }
        pane.piece = fresh.piece
        let held = Self.values(shelved.document.elements).merging(owed(on: shelved.ref)) { $1 }, was = pane.controls
        for (id, value) in held where fresh.controls[id] != nil || pane.controls[id] != nil { pane.controls[id] = value }
        for (id, value) in pane.controls where held[id] == nil && Self.keepable([id: value]) != nil { pane.controls[id] = nil }
        pane.hands = Self.hands(pane.hands, on: was, still: pane.controls)
        pane.drawnFrom = nil
    }

    func pieceMoved(_ showing: Showing) async {
        guard let pane = holding(showing), let piece = pane.piece, piece.follows, pane.showing.state.live else { return }
        let read: Shelved
        do { read = try await Self.shelved(piece.ref, root: dataRoot) } catch let failure as PartCallError where failure.code == "piece_gone" {
            return await pieceLost(showing)
        } catch {
            note("The piece \(piece.ref) could not be read again: " + error.localizedDescription)
            return
        }
        guard var current = holding(showing), let now = current.piece, now.ref == read.ref, read.version > now.version else { return }
        let reads = current.reads
        do { try take(read, into: &current) } catch {
            current.piece?.version = read.version
            current.take(.failure(Self.refusal(error).failure), from: Self.basis(current))
            held[showing.key] = current
            return await publish(showing, moved: true)
        }
        held[showing.key] = current
        remember(current)
        await recompute(showing)
        if reads != current.reads, let drawn = holding(showing) { await serve(drawn) }
    }

    private func pieceLost(_ showing: Showing) async {
        guard var pane = holding(showing) else { return }
        if pane.session == Self.shelf {
            await end(pane.showing)
            return
        }
        if let whole = Self.whole(pane) { pane.face = .fixed(whole) }
        pane.piece = nil
        held[showing.key] = pane
        remember(pane)
        await publish(showing, moved: true)
    }

    func owe(_ controls: [String: JSONValue], by hand: String, on ref: String?) {
        guard let ref, let edits = Self.keepable(controls) else { return }
        for (id, value) in edits { owing[ref, default: Owing()].edits[id] = Owing.Edit(value: value, hand: hand) }
        owing[ref]?.due = true
    }

    func saveToPiece(_ ref: String) async {
        let edits = owing[ref]?.edits ?? [:]
        owing[ref]?.due = false
        do {
            try await Self.lay(edits, on: ref, root: dataRoot)
            for (id, edit) in edits where owing[ref]?.edits[id]?.made == edit.made { owing[ref]?.edits[id] = nil }
            owing[ref]?.fault = nil
            if owing[ref]?.edits.isEmpty == true { owing[ref] = nil }
        } catch {
            owing[ref]?.fault = error.localizedDescription
            note("What was set in the piece \(ref) is not saved in Make: " + error.localizedDescription)
        }
    }

    func unsaved(_ id: String, on ref: String?) async -> String? {
        await savingSettings?.value
        guard let ref, let owing = owing[ref], owing.edits[id] != nil else { return nil }
        return owing.fault ?? "it is still being saved"
    }

    @concurrent private static func lay(_ edits: [String: Owing.Edit], on ref: String, root: URL) async throws {
        let studio = MakeStudio(dataRoot: root), chosen = try await DeskStore(dataRoot: root).chosenVersions()
        for hand in Set(edits.values.map(\.hand)).sorted() {
            let laid = try studio.change(ref, by: hand, keeping: chosen) { document in
                var changed = false
                for (id, edit) in edits.sorted(by: { $0.key < $1.key }) where edit.hand == hand {
                    let set = PartFace.Value(edit.value)
                    guard let at = document.elements.firstIndex(where: { $0.id == id }) else {
                        document.add(["id": .string(id), "type": .string("setting"), "value": set])
                        changed = true
                        continue
                    }
                    let element = document.elements[at]
                    if element.type == "mark" {
                        let crossed: PartFace.Value? = set == .bool(true) ? .bool(true) : nil
                        guard element.fields["crossed"] != crossed else { continue }
                        document.elements[at].fields["crossed"] = crossed
                    } else {
                        guard element.fields["value"].map({ same($0, set) }) != true else { continue }
                        document.elements[at].fields["value"] = set
                    }
                    changed = true
                }
                return changed
            }
            if let laid, hand == "owner" {
                AbilityStore(dataRoot: root).signal("make.changed", ["ref": .string(ref), "version": .int(Int64(laid.version.n))])
            }
        }
    }

    static func same(_ one: PartFace.Value, _ other: PartFace.Value) -> Bool {
        one == other || one.doubleValue != nil && one.doubleValue == other.doubleValue
    }

    func stand(_ ref: String, version: Int? = nil) async throws -> String {
        let read = try await Self.shelved(ref, version: version, root: dataRoot)
        let id = read.newest ? ref : "\(ref):\(read.version)", key = PageFaceKey.pane(Self.shelf, id)
        if let standing = held[key]?.showing {
            held[key]?.showing.since = Date()
            await pieceMoved(standing)
            if holding(standing)?.reads.isEmpty == false, await !pages.seen(key) { await readAgain(standing) }
            return key
        }
        let pane = try await drawing(read, as: id), showing = pane.showing
        if held[key] != nil { return key }
        hold(pane)
        followPieces()
        await recompute(showing, moved: true)
        if let standing = holding(showing) { await serve(standing) }
        await clearShelf()
        return key
    }

    private func drawing(_ read: Shelved, as id: String) async throws -> Pane {
        let turn = Turn(root: dataRoot, session: Self.shelf)
        let showing = Showing(session: Self.shelf, pane: id, id: UUID().uuidString, turn: turn.id, state: .home, rowed: false)
        var pane = try Self.pane(of: read, showing: showing, turn: turn)
        pane.results = try await firstReads(pane.reads, turn: turn, door: pageDoor)
        let basis = Self.basis(pane)
        var drawn = await Self.projected(pane, tools: tools)
        if case .success(let projection) = drawn, case .failure(let faulted) = PartFace.admitted(projection.face, admitting: true) {
            drawn = .failure(faulted.failure)
        }
        try Task.checkCancellation()
        pane.take(drawn, from: basis)
        return pane
    }

    public func tabled(_ ref: String, version: Int) async throws -> [BoardDocument.Element] {
        let pane = try await drawing(Self.shelved(ref, version: version, root: dataRoot), as: "\(ref):\(version)")
        if let failure = pane.failure {
            throw MakeStudio.Refusal(reason: "view_not_drawn", message: "This view does not draw now (\(failure)), so there is nothing to write as a table. Nothing was written.")
        }
        return try Self.drawn(pane).tabled
    }

    func controls(on ref: String) async throws -> [String: PartFace.Control]? {
        let key = try? await stand(ref)
        try Task.checkCancellation()
        guard let key, let pane = held[key], pane.failure == nil else { return nil }
        return Self.controls(of: pane).rows
    }

    private func clearShelf() async {
        var unseen: [Showing] = []
        for pane in panes(in: Self.shelf).sorted(by: { $0.showing.since < $1.showing.since }) {
            if await !pages.seen(pane.key) { unseen.append(pane.showing) }
        }
        for showing in unseen.dropLast(Self.liveInPlace) { await end(showing) }
    }

    var pageDoor: Door { { [tools] call in try await tools.pageReply(call, envelope: .native("background:page-read")) } }

    private func readAgain(_ showing: Showing) async {
        guard let pane = holding(showing) else { return }
        var answers: [String: LiveFaces.Outcome] = [:]
        for (name, read) in pane.reads { answers[name] = await LiveFaces.Outcome.reading(read, through: pageDoor) }
        guard var current = holding(showing), current.reads == pane.reads else { return }
        for (name, answer) in answers { current.results[name] = answer.after(current.results[name]) }
        current.drawnFrom = nil
        held[showing.key] = current
        await serve(current)
        await recompute(showing)
    }

    func standingFace(_ ref: String) async throws -> (face: PartFace, rows: [String: PartFace.Row], parts: [BoardDocument.Element]) {
        let key = try await stand(ref)
        guard let pane = held[key] else { throw Self.gone }
        let face = try pane.published ?? Self.drawn(pane)
        let rows = face.allRows.filter { row in
            row.control?.call?.action == Self.setter && !NativeAgentSecretRedactor.isSecretName(row.id, use: .scriptInput)
        }
        return (Self.still(face), Dictionary(rows.map { ($0.id, $0) }) { first, _ in first }, pane.piece?.parts ?? [])
    }

    static func laid(_ parts: [BoardDocument.Element], on face: JSONValue) -> JSONValue {
        guard case .object(var fields) = face, case .array(let given)? = fields["sections"] else { return face }
        let named = Dictionary(parts.map { ($0.id, $0) }) { first, _ in first }
        var placed = Set(ids(face, titled: true))
        var sections: [JSONValue] = []
        for section in given {
            guard case .object(var drawn) = section, case .array(let rows)? = drawn["rows"] else {
                sections.append(section)
                continue
            }
            var kept: [JSONValue] = []
            for row in rows {
                guard case .object(var words) = row, words["title"] == nil || words["title"] == .null, let id = words["id"]?.stringValue else {
                    kept.append(row)
                    continue
                }
                guard let part = named[id], let own = Self.row(part) else { continue }
                placed.insert(id)
                words.merge(own) { $1 }
                kept.append(.object(words))
            }
            drawn["rows"] = .array(kept)
            sections.append(.object(drawn))
        }
        var before: String?
        for part in parts {
            if !placed.contains(part.id) {
                if let row = Self.row(part) { Self.insert(.object(row), below: before, in: &sections) }
                else if part.type == "picture", let ref = part.string("piece") {
                    var block: [String: JSONValue] = ["src": .string("piece:" + ref)]
                    block["caption"] = part.string("caption").map(JSONValue.string)
                    sections.append(.object(["id": .string(part.id), "block": .object(["kind": .string("view"), "key": .string(part.id),
                                                                                         "view": .object(block)])]))
                    continue
                } else { continue }
            }
            before = part.id
        }
        fields["sections"] = .array(sections)
        return .object(fields)
    }

    static func ids(_ face: JSONValue, titled: Bool) -> [String] {
        func ids(_ rows: JSONValue?) -> [String] {
            (rows?.arrayValue ?? []).flatMap { row -> [String] in
                guard let fields = row.objectValue else { return [] }
                let own = (fields["title"]?.stringValue != nil) == titled ? fields["id"]?.stringValue : nil
                return [own].compactMap { $0 } + ids(fields["rows"])
            }
        }
        return (face.objectValue?["sections"]?.arrayValue ?? []).flatMap { ids($0.objectValue?["rows"]) }
    }

    private static func row(_ part: BoardDocument.Element) -> [String: JSONValue]? {
        var row: [String: JSONValue] = ["id": .string(part.id)]
        switch part.type {
        case "paragraph": row["title"] = .string(part.string("text") ?? "")
        case "mark":
            row["title"] = .string(part.string("text") ?? part.string("title") ?? part.id)
            row["control"] = .object(["on": .bool(part.fields["crossed"] == .bool(true))])
        case "row":
            row["title"] = .string(part.string("title") ?? part.string("text") ?? part.id)
            row["detail"] = part.string("detail").map(JSONValue.string)
            row["value"] = part.fields["value"].flatMap(said).map(JSONValue.string)
            if part.fields["crossed"] == .bool(true) { row["tone"] = .string("done") }
        default: return nil
        }
        return row
    }

    static func said(_ value: PartFace.Value) -> String? {
        switch value {
        case .string(let words): words
        case .int, .double: value.doubleValue.map(amount)
        case .bool(let on): on ? "Yes" : "No"
        case .null, .array, .object: nil
        }
    }

    private static func insert(_ row: JSONValue, below before: String?, in sections: inout [JSONValue]) {
        for index in sections.indices {
            guard case .object(var section) = sections[index], case .array(var rows)? = section["rows"], section["block"] == nil || section["block"] == .null
            else { continue }
            if let before {
                guard let at = rows.firstIndex(where: { $0.objectValue?["id"] == .string(before) }) else { continue }
                rows.insert(row, at: at + 1)
            } else { rows.insert(row, at: 0) }
            section["rows"] = .array(rows)
            sections[index] = .object(section)
            return
        }
        sections.append(.object(["id": .string("contents"), "rows": .array([row])]))
    }
}
