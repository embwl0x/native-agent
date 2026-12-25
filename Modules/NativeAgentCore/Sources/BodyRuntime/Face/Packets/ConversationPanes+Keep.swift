import DeskCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ConversationPanes+Keep.swift` | Keep: a view asked to stay becomes a piece in Make, from the user's press on its bar or the agent's own act, once however often it is asked: its face or code, reads, keys, glass and admitted addresses as its declaration, what was set in it as settings that say whose hand set each, and a fixed face's own rows lifted out of it as rows with their ids, so each can be changed by itself; the pane stays open and is that piece from then on, and showing it again with a new face lays the new design on the same piece; and the one frame every pane's code is drawn in, which lays what was set over what it drew |

extension ConversationPanes {
    static func faceCode(_ code: String) -> String {
        """
        function face(input) {
            if (!paneFace) throw new Error("The pane's code defines no function face(input).");
            const drawn = paneFace(input);
            if (!drawn || typeof drawn !== "object" || !Array.isArray(drawn.sections)) return drawn;
            if (typeof input.title === "string" && typeof drawn.title !== "string") drawn.title = input.title;
            const controls = input.controls && typeof input.controls === "object" ? input.controls : {};
            const held = (key) => Object.prototype.hasOwnProperty.call(controls, key);
            const visit = (rows) => {
                for (const row of Array.isArray(rows) ? rows : []) {
                    if (!row || typeof row !== "object") continue;
                    const control = row.control;
                    if (control && typeof control === "object" && held(row.id)) {
                        const value = controls[row.id];
                        if ("on" in control) control.on = value === true;
                        else if ("options" in control) control.selected = String(value);
                        else if ("text" in control) control.text = String(value);
                        else if (control.number && typeof control.number === "object") control.number.value = Number(value);
                        else if ("date" in control) control.date = String(value);
                    }
                    visit(row.rows);
                }
            };
            for (const section of drawn.sections) {
                if (!section || typeof section !== "object") continue;
                visit(section.rows);
                const block = section.block;
                const values = block && typeof block.key === "string" && held(block.key) ? controls[block.key] : null;
                if (values && typeof values === "object" && Array.isArray(block.fields)) {
                    for (const field of block.fields) {
                        if (field && Object.prototype.hasOwnProperty.call(values, field.id)) field.value = values[field.id];
                    }
                }
            }
            return drawn;
        }

        const paneShown = face;
        const paneFace = (function () {
        \(code)
        ;return typeof face === "function" && face !== paneShown ? face : null;
        })();
        """
    }

    func keep(_ pane: Pane, reason: MakeStudio.Reason? = nil) async throws -> (ref: String, words: String) {
        guard keeping.insert(pane.key).inserted else {
            throw PartCallError(code: "keep_underway", message: "This pane is already being kept.")
        }
        defer { keeping.remove(pane.key) }
        let now = holding(pane.showing) ?? pane
        if let piece = now.piece { return (piece.ref, "It is already in Make as \u{201C}\(now.title)\u{201D}.") }
        if let unkept = Self.unkept(now) {
            throw PartCallError(code: unkept.code, message: "This pane is not kept: " + unkept.why + "; it stays a pane. Nothing was kept.")
        }
        let document = try Self.document(of: now, over: BoardDocument(), since: [:])
        let made = try await Self.shelve(document, called: now.title, reason: reason ?? .init(conversation: now.session), root: dataRoot)
        let words = "Kept in Make as \u{201C}\(now.title)\u{201D}."
        guard holding(now.showing) != nil else { return (made.ref, words) }
        try await bind(made, to: now.showing, laid: now.controls, stays: true)
        return (made.ref, words + " It stays open here, and it is the same one there.")
    }

    private func bind(_ made: Shelved, to showing: Showing, laid: [String: JSONValue], stays: Bool = false) async throws {
        guard var pane = holding(showing) else { return }
        for (id, hand) in pane.hands where laid[id] != pane.controls[id] {
            if let value = pane.controls[id] { owe([id: value], by: hand, on: made.ref) }
        }
        try take(made, into: &pane)
        if stays, pane.showing.state.live {
            pane.expiry?.cancel()
            (pane.expiry, pane.until) = (nil, .closed)
        }
        held[showing.key] = pane
        remember(pane)
        followPieces()
        keepSettings(of: pane)
        await recompute(showing, moved: true)
        listenForEnds()
    }

    func keepPane(session: String, id: String, reason: MakeStudio.Reason? = nil) async throws -> (ref: String, words: String) {
        try await keep(pick(session, id.trimmingCharacters(in: .whitespacesAndNewlines)), reason: reason)
    }

    func redesign(_ showing: Showing, on ref: String, since read: [String: JSONValue]) async -> String? {
        guard let pane = holding(showing) else { return nil }
        do {
            try await bind(Self.relay(pane, on: ref, since: read, root: dataRoot), to: showing, laid: pane.controls)
            return nil
        } catch { return Self.refusal(error).failure.message }
    }

    @concurrent private static func relay(_ pane: Pane, on ref: String, since read: [String: JSONValue], root: URL) async throws -> Shelved {
        _ = try MakeStudio(dataRoot: root).change(ref, by: "agent", keeping: await DeskStore(dataRoot: root).chosenVersions()) { stood in
            let next = try document(of: pane, over: stood, since: read)
            guard next != stood else { return false }
            stood = next
            return true
        }
        return try await shelved(ref, root: root)
    }

    @concurrent private static func shelve(_ document: BoardDocument, called title: String, reason: MakeStudio.Reason, root: URL) async throws -> Shelved {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("make-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent(FaceMakeVersion.fileName(title, type: BoardDocument.viewType))
        try Data(document.text.utf8).write(to: file)
        let added = try MakeStudio(dataRoot: root).add(file, reason: reason, keeping: [:])
        return try await shelved(added.ref, root: root)
    }

    static func document(of pane: Pane, over stood: BoardDocument, since read: [String: JSONValue]) throws -> BoardDocument {
        var document = stood
        var view: [String: JSONValue] = ["title": .string(pane.title)]
        var settings = pane.controls
        if case .code(let code) = pane.face { view["code"] = .string(code) }
        else if let face = whole(pane) {
            view["face"] = lifting(face, into: &document)
            settings.merge(standing(try drawn(pane))) { set, _ in set }
        } else { throw PartCallError(code: "keep_elsewhere", message: "This shows something that is already kept where it lives, so there is nothing to keep.") }
        view["reads"] = pane.given
        view["keys"] = pane.keys
        if let glass = pane.glass {
            var look: [String: JSONValue] = [:]
            look["tint"] = glass.tint.map(JSONValue.string)
            look["clearness"] = glass.clearness.map(JSONValue.double)
            view["glass"] = .object(look)
        }
        if !pane.addresses.isEmpty { view["addresses"] = .array(pane.addresses.sorted().map(JSONValue.string)) }
        document.fields["view"] = .object(view.mapValues(PartFace.Value.init))
        settings = keepable(settings) ?? [:]
        let stands = values(document.elements.filter { $0.type == "setting" })
        document.elements.removeAll { $0.type == "setting" && settings[$0.id] == nil && stands[$0.id] == read[$0.id] }
        for (id, value) in settings.sorted(by: { $0.key < $1.key }) {
            let value = PartFace.Value(value)
            if let at = document.elements.firstIndex(where: { $0.id == id }) {
                guard document.elements[at].type == "setting", stands[id] == read[id], stands[id].map({ same(PartFace.Value($0), value) }) != true else { continue }
                document.elements[at].fields["value"] = value
            } else if read[id] == nil {
                var added: [String: PartFace.Value] = ["id": .string(id), "type": .string("setting"), "value": value]
                added["by"] = (pane.controls[id] == nil ? "agent" : pane.hands[id]).map(PartFace.Value.string)
                document.add(added)
            }
        }
        return document
    }

    private static func standing(_ face: PartFace) -> [String: JSONValue] {
        var values: [String: JSONValue] = [:]
        for row in face.allRows where row.id != leverRow {
            guard let control = row.control else { continue }
            values[row.id] = control.on.map(JSONValue.bool) ?? (control.options != nil ? control.selected : control.text).map(JSONValue.string)
                ?? control.number.map { JSONValue.double($0.value) } ?? control.date.map(JSONValue.string)
        }
        return values
    }

    private static func lifting(_ face: JSONValue, into document: inout BoardDocument) -> JSONValue {
        guard case .object(var fields) = face, case .array(let given)? = fields["sections"] else { return face }
        let before = Set(document.view?["face"].map { ids(JSONValue($0), titled: false) } ?? [])
        var now: Set<String> = []
        fields["sections"] = .array(given.map { section in
            guard case .object(var drawn) = section, case .array(let rows)? = drawn["rows"] else { return section }
            drawn["rows"] = .array(rows.map { row in
                guard case .object(var words) = row, let id = words["id"]?.stringValue, !now.contains(id),
                      lift(&words, id: id, into: &document) else { return row }
                now.insert(id)
                return .object(words)
            })
            return .object(drawn)
        })
        document.elements.removeAll { before.contains($0.id) && !now.contains($0.id) && $0.type != "setting" }
        return .object(fields)
    }

    private static func lift(_ words: inout [String: JSONValue], id: String, into document: inout BoardDocument) -> Bool {
        guard let title = words["title"]?.stringValue else { return false }
        let at = document.elements.firstIndex { $0.id == id }, type = at.map { document.elements[$0].type } ?? "row"
        let control = words["control"].flatMap { $0 == .null ? nil : $0 }
        var element = at.map { document.elements[$0].fields } ?? ["id": .string(id), "type": .string("row"), "by": .string("agent")]
        switch type {
        case "row" where control == nil:
            for key in ["title", "detail", "value"] {
                let said = words.removeValue(forKey: key).flatMap { $0 == .null ? nil : PartFace.Value($0) }
                if key == "value", let stood = element[key], let said, Self.said(stood) == said.stringValue { continue }
                element[key] = said
            }
        case "paragraph" where control == nil:
            element["text"] = .string(title)
            words["title"] = nil
        case "mark" where control?.objectValue?["on"]?.boolValue != nil:
            element["text"] = .string(title)
            element["crossed"] = control?.objectValue?["on"] == .bool(true) ? .bool(true) : nil
            (words["title"], words["control"]) = (nil, nil)
        default: return false
        }
        if let at { document.elements[at].fields = element } else { document.elements.append(.init(element)) }
        return true
    }
}
