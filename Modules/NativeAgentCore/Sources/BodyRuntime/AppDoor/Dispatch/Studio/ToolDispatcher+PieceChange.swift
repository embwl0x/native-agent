import DeskCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import UniformTypeIdentifiers
// Blueprint: | `ToolDispatcher+PieceChange.swift` | One part of one piece put, crossed off or removed, whoever's hand it is: the table and a whiteboard through the canvas edits, a table's row or cell, a document's paragraph or mark, a film's place or sound and a view's settings and rows by their ids, a setting only on a control the view draws and only to what it takes, unless the view does not draw; the later act wins on that part only, and an answer says whose change it went over |

extension ToolDispatcher {
    package func pieceChange(verb: String, input given: [String: JSONValue], by: String, contact: Bool = false,
                             land: ((() throws -> JSONValue) throws -> JSONValue)? = nil) async throws -> JSONValue {
        var input = given.filter { $0.key != "verb" && !$0.key.hasPrefix("__") && $0.value != .null }
        let ref = input.removeValue(forKey: "ref")?.scalarText?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? MakeStudio.tableRef
        guard !contact || ref == MakeStudio.tableRef else {
            return Self.pieceRefusal("not_on_the_table", "Only the table takes marks from a contact. Nothing changed.")
        }
        let studio = MakeStudio(dataRoot: dataRoot)
        do {
            if ref == MakeStudio.tableRef { return try await canvasChange(verb: verb, ref: ref, input: input, by: by, contact: contact, land: land) }
            guard let meta = try studio.readMeta(ref), let newest = meta.versions.last else {
                return Self.pieceRefusal("unknown_ref", "No Make ref is called \(ref). Read page:make for the shelf. Nothing changed.")
            }
            let type = MakeStudio.fileType(studio.url(ref, newest))
            if BoardDocument.isBoard(type: type) {
                return try await canvasChange(verb: verb, ref: ref, input: input, by: by, contact: false, land: nil)
            }
            if let address = input["piece"]?.stringValue, let made = DeskThing.madeRef(address) {
                input["piece"] = .string(made)
            }
            var act = PieceAct(verb: verb, ref: ref, type: type, input: input, by: by)
            if let refusal = act.refusal { return Self.pieceRefusal(refusal.reason, refusal.message) }
            if act.sets, try act.sets(in: studio.board(ref, newest)) { act.controls = try await NativeAgentEngine.forRoot(dataRoot).panes.controls(on: ref) }
            return try act.lay(on: studio, keeping: await deskStore().chosenVersions())
        } catch let refusal as MakeStudio.Refusal {
            return Self.pieceRefusal(refusal.reason, refusal.message)
        }
    }

    private func canvasChange(verb: String, ref: String, input: [String: JSONValue], by: String, contact: Bool,
                              land: ((() throws -> JSONValue) throws -> JSONValue)?) async throws -> JSONValue {
        var input = input
        if let address = input["piece"]?.stringValue, let made = DeskThing.madeRef(address) {
            input["piece"] = .string(DeskPiece.scheme + made)
        }
        if let type = input["type"]?.stringValue, BoardDocument.flowTypes.contains(type) {
            return Self.pieceRefusal("invalid_input", """
                A canvas holds shape, text, container, arrow and stroke. \(type) belongs in a table, a document or a view. Nothing changed.
                """)
        }
        if verb == "put", let said = input.removeValue(forKey: "value") {
            guard input["text"] == nil, let words = said.scalarText else {
                return Self.pieceRefusal("invalid_input", "On a canvas, text holds an element's words. Nothing changed.")
            }
            input["text"] = .string(words)
        }
        return try await tableChange(verb: verb, ref: ref, input: input, by: by, contact: contact, land: land)
    }

    static func pieceRefusal(_ reason: String, _ detail: String) -> JSONValue {
        ChatToolOutcome.refusedBeforeRunning(.object(["status": .string("failed"), "reason": .string(reason), "detail": .string(detail)]))
    }
}

struct PieceAct {
    struct Wrong: Error { let reason: String; let message: String }

    let verb: String
    let ref: String
    let type: String
    let input: [String: JSONValue]
    let by: String
    var controls: [String: PartFace.Control]?

    var sets: Bool { isView && verb == "put" && input["value"] != nil }

    func sets(in document: BoardDocument) -> Bool {
        (input["id"]?.stringValue.flatMap(document.element)?.type ?? input["type"]?.stringValue) == "setting"
    }

    private var isSheet: Bool { SheetTable.delimiter(type: type) != nil }
    private var isView: Bool { type == BoardDocument.viewType }
    private var isReel: Bool { type == Reel.type }
    private var types: [String] { isSheet ? ["row"] : isReel ? Reel.partTypes : isView ? BoardDocument.flowTypes : ["paragraph", "mark"] }

    private static let lengths: Set = ["seconds", "in", "at", "level"]

    var refusal: Wrong? {
        let known: Set<String> = switch verb {
        case "put" where isReel: Self.lengths.union(["id", "type", "text", "value", "piece", "after", "if_text"])
        case "put": ["id", "type", "text", "value", "column", "cells", "title", "detail", "caption", "piece", "crossed", "after", "if_text"]
        case "cross": ["id", "crossed", "if_text"]
        default: ["id", "if_text"]
        }
        if let other = input.keys.sorted().first(where: { !known.contains($0) }) {
            return wrong("\(other) is not part of piece.\(verb) on this piece: it takes \(known.sorted().joined(separator: ", ")).")
        }
        if let id = input["id"] {
            guard let id = id.stringValue, !id.isEmpty, id.count <= 80, !id.contains(where: \.isNewline) else { return wrong("id is an element id from make.read.") }
        } else if verb != "put" || input["type"] == nil { return wrong("id names the element, from make.read {ref:\"\(ref)\"}; a new one needs its type.") }
        if let kind = input["type"] {
            guard let kind = kind.stringValue, types.contains(kind) else { return wrong("This piece holds \(types.joined(separator: ", ")).") }
        }
        if let crossed = input["crossed"], crossed.boolValue == nil { return wrong("crossed is true or false.") }
        for key in ["text", "title", "detail", "caption", "column", "after", "if_text", "piece"] {
            if let said = input[key], said.scalarText.map({ $0.count > 20_000 }) ?? true { return wrong("\(key) is words, at most 20,000 characters.") }
        }
        if input["column"] != nil, !isSheet || input["value"] == nil { return wrong("column names one cell of a table's row, with value.") }
        if isSheet, verb == "cross" { return wrong("A table's row isn't crossed off; piece.put changes a cell and piece.remove takes the row out.") }
        return nil
    }

    private func wrong(_ message: String) -> Wrong { Wrong(reason: "invalid_input", message: message + " Nothing changed.") }

    func lay(on studio: MakeStudio, keeping chosen: MakeStudio.Chosen) throws -> JSONValue {
        var id = input["id"]?.stringValue ?? "", was: BoardDocument.Element?, stands: BoardDocument?
        let laid: (version: MakeStudio.Version, document: BoardDocument)?
        do {
            if isReel { try checkTake(on: studio) }
            laid = try studio.change(ref, by: by, keeping: chosen) { document in
                let at = document.elements.firstIndex { $0.id == id }
                if let at { was = document.elements[at] }
                stands = document
                if at == nil, verb != "put" || input["type"] == nil {
                    throw Wrong(reason: "not_found", message: "Nothing in \(ref) is called \(id). make.read {ref:\"\(ref)\"} gives its ids. Nothing changed.")
                }
                if at != nil, let kind = input["type"], !isView || kind != .string("setting") { throw Wrong(reason: "exists", message: "\(ref) already has a \(id). Nothing changed.") }
                if let read = input["if_text"]?.scalarText, let was, !Self.reads(was.string("text") ?? "", as: read) {
                    throw Wrong(reason: "words_changed", message: "Its words changed after they were read. Nothing changed.")
                }
                if verb == "remove" { return document.remove(id) }
                var element = was ?? .init([:])
                if verb == "cross" { try cross(&element) } else { try put(&element, in: document) }
                guard let at else {
                    let place = try spot(in: document) ?? document.elements.count
                    id = document.add(element.fields)
                    let made = document.elements.removeLast()
                    document.elements.insert(made, at: min(place, document.elements.count))
                    return true
                }
                let place = input["after"] == nil ? nil : try spot(in: document)
                guard element != was || place != nil && place != at && place != at + 1 else { return false }
                document.elements[at] = element
                if let place, place != at, place != at + 1 {
                    let moved = document.elements.remove(at: at)
                    document.elements.insert(moved, at: place > at ? place - 1 : place)
                }
                return true
            }
        } catch let wrong as Wrong { return ToolDispatcher.pieceRefusal(wrong.reason, wrong.message) }
        return try receipt(id, was: was, in: laid?.document ?? stands, version: laid?.version)
    }

    private static func reads(_ stored: String, as opening: String) -> Bool {
        stored == opening || NativeAppSecretRedactor.redactText(stored) == opening
    }

    private func spot(in document: BoardDocument) throws -> Int? {
        guard let after = input["after"]?.scalarText else { return nil }
        if after == "top" { return isSheet ? min(1, document.elements.count) : 0 }
        guard let index = document.elements.firstIndex(where: { $0.id == after }) else {
            throw Wrong(reason: "not_found", message: "after names an element id, or top. Nothing in \(ref) is called \(after). Nothing changed.")
        }
        return index + 1
    }

    private func cross(_ element: inout BoardDocument.Element) throws {
        guard element.type == "mark" || element.type == "row" else {
            throw Wrong(reason: "invalid_input", message: "Only a mark is crossed off, and \(element.id) is a \(element.type). Nothing changed.")
        }
        let stands = element.fields["crossed"] == .bool(true), meant = input["crossed"]?.boolValue ?? !stands
        element.fields["crossed"] = meant ? .bool(true) : nil
    }

    private func checkTake(on studio: MakeStudio) throws {
        guard let said = input["piece"]?.scalarText?.trimmedNonEmpty else { return }
        guard let take = Reel.Take(said), let found = try studio.pointed(take.address) else {
            throw Wrong(reason: "unknown_ref", message: "piece names a piece in Make, <ref> or <ref>@<version>, and \(said) is none. Nothing changed.")
        }
        let kind = MakeStudio.fileType(found.file)
        guard kind != Reel.type, Sight.isSeen(type: kind) || UTType(filenameExtension: kind)?.conforms(to: .audio) == true else {
            throw wrong("A film shows a video, a picture, a page, a document or a model and plays a sound; \(take.ref) is a \(MakeStudio.kindWord(type: kind).lowercased()).")
        }
    }

    private func film(_ element: inout BoardDocument.Element) throws {
        if let said = input["text"] ?? input["value"] {
            guard let words = said.scalarText else { throw wrong("text is this part's words.") }
            element.fields["text"] = .string(words)
        }
        if let said = input["piece"]?.scalarText { element.fields["piece"] = said.trimmedNonEmpty.map { .string($0.lowercased()) } }
        for key in Self.lengths.sorted() {
            guard let given = input[key] else { continue }
            guard let number = PartFace.Value(given).doubleValue ?? given.stringValue.flatMap(Double.init) else { throw wrong("\(key) is a number.") }
            element.fields[key] = Int64(exactly: number).map(PartFace.Value.int) ?? .double(number)
        }
        if let fault = Reel.fault(of: element) { throw wrong(fault) }
    }

    private func put(_ element: inout BoardDocument.Element, in document: BoardDocument) throws {
        if let id = input["id"]?.stringValue { element.fields["id"] = .string(id) }
        if element.type.isEmpty, let type = input["type"]?.stringValue { element.fields["type"] = .string(type) }
        let kind = element.type
        if isSheet { return try cells(&element, in: document) }
        if isReel { return try film(&element) }
        if let value = input["value"] {
            switch kind {
            case "mark" where value.boolValue != nil: element.fields["crossed"] = value.boolValue == true ? .bool(true) : nil
            case "mark", "paragraph":
                guard let words = value.scalarText else { throw wrong("value is this part's words.") }
                element.fields["text"] = .string(words)
            case "row", "setting":
                let given = try kept(value, over: element.fields["value"])
                if kind == "setting", let controls {
                    guard let control = controls[element.id] else {
                        throw wrong("\(element.id.isEmpty ? "A setting's id" : element.id) is no control on this view" + (controls.isEmpty ? ", which draws none."
                            : "; its controls are " + controls.keys.sorted().joined(separator: ", ") + "."))
                    }
                    let set = JSONValue(given)
                    guard ConversationPanes.fitted(set, to: control) != nil else { throw wrong("\(element.id) " + ConversationPanes.takes(control, not: set)) }
                }
                element.fields["value"] = given
            default: throw wrong("A \(kind) has no value.")
            }
        }
        for key in ["text", "title", "detail", "caption", "piece"] {
            guard let said = input[key]?.scalarText else { continue }
            guard isView || key == "text" else { throw wrong("A document's parts hold text.") }
            element.fields[key] = .string(said)
        }
        if let crossed = input["crossed"]?.boolValue {
            guard kind == "mark" || kind == "row" else { throw wrong("Only a mark is crossed off.") }
            element.fields["crossed"] = crossed ? .bool(true) : nil
        }
        if let cells = input["cells"] {
            guard kind == "row", cells.arrayValue != nil || cells.objectValue != nil else { throw wrong("cells belong to a row, as a list or by name.") }
            if let named = cells.objectValue, let stood = element.fields["cells"]?.members {
                element.fields["cells"] = .object(stood.merging(named.mapValues(PartFace.Value.init)) { $1 })
            } else { element.fields["cells"] = PartFace.Value(cells) }
        }
        if ["paragraph", "mark"].contains(kind), element.string("text")?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
            throw wrong("A \(kind) needs its text; piece.remove takes one out.")
        }
        if kind == "mark", !isView, element.string("text")?.contains(where: \.isNewline) == true { throw wrong("A mark is one line.") }
        if kind == "picture", element.string("piece") == nil { throw wrong("A picture names the piece it shows: piece:\"<ref>\".") }
        if kind == "setting", element.fields["value"] == nil { throw wrong("A setting needs its value.") }
    }

    private func kept(_ value: JSONValue, over stood: PartFace.Value?) throws -> PartFace.Value {
        let given = PartFace.Value(value)
        if case .bool? = stood, let said = value.stringValue?.lowercased() {
            if ["on", "yes", "true"].contains(said) { return .bool(true) }
            if ["off", "no", "false"].contains(said) { return .bool(false) }
            throw wrong("This part is on or off.")
        }
        guard let was = stood?.doubleValue else { return given }
        let amount = given.doubleValue ?? value.stringValue.flatMap { words in
            Double(words.filter { !$0.isWhitespace && $0 != "," && $0 != "$" && $0 != "\u{20AC}" && $0 != "\u{A3}" })
        }
        guard let amount, amount.isFinite else { throw wrong("This part holds a number.") }
        if amount == was, let stood { return stood }
        return Int64(exactly: amount).map(PartFace.Value.int) ?? .double(amount)
    }

    private func cells(_ element: inout BoardDocument.Element, in document: BoardDocument) throws {
        if let other = input.keys.sorted().first(where: { !["id", "type", "column", "value", "cells", "after", "if_text"].contains($0) }) {
            throw wrong("\(other) isn't part of a table's row: use cells, or column and value.")
        }
        guard input["cells"] != nil || input["column"] != nil || input["type"] != nil || input["after"] != nil else {
            throw wrong("Changing a row takes column and value, or cells.")
        }
        var row = element.fields["cells"]?.items?.map { $0.stringValue ?? "" } ?? []
        let headings = document.elements.first?.fields["cells"]?.items?.map { $0.stringValue ?? "" } ?? []
        func set(_ column: Int, _ value: JSONValue) throws {
            guard let words = value.scalarText ?? (value == .null ? "" : nil) else { throw wrong("A cell holds words or a number.") }
            if row.count <= column { row += Array(repeating: "", count: column + 1 - row.count) }
            row[column] = words
        }
        func place(_ name: String) throws -> Int { try column(name, headings: headings, width: row.count) }
        if let column = input["column"]?.scalarText, let value = input["value"] { try set(try place(column), value) }
        switch input["cells"] {
        case nil: break
        case .array(let list)?: for (index, value) in list.enumerated() { try set(index, value) }
        case .object(let named)?: for (name, value) in named.sorted(by: { $0.key < $1.key }) { try set(try place(name), value) }
        default: throw wrong("cells is a list in column order, or an object by column name.")
        }
        element.fields["cells"] = .array(row.map(PartFace.Value.string))
    }

    private func column(_ name: String, headings: [String], width: Int) throws -> Int {
        func plain(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        let same = headings.indices.filter { plain(headings[$0]) == plain(name) }
        if same.count == 1 { return same[0] }
        if let lettered = (0..<max(headings.count + 1, width)).first(where: { SheetTable.letters($0) == name.uppercased() }) { return lettered }
        throw wrong(same.isEmpty ? "No column is called \(name): they are \(headings.joined(separator: ", ")), or A, B, C."
            : "More than one column is called \(name); name it by its letter.")
    }

    private func value(of element: BoardDocument.Element, in document: BoardDocument) -> PartFace.Value? {
        guard isSheet else {
            switch element.type {
            case "mark" where input["value"]?.boolValue != nil: return .bool(element.fields["crossed"] == .bool(true))
            case "mark", "paragraph", "place", "sound": return element.fields["text"]
            default: return element.fields["value"]
            }
        }
        let headings = document.elements.first?.fields["cells"]?.items?.map { $0.stringValue ?? "" } ?? []
        guard let cells = element.fields["cells"]?.items, let name = input["column"]?.scalarText,
              let index = try? column(name, headings: headings, width: cells.count), cells.indices.contains(index) else { return nil }
        return cells[index]
    }

    private func receipt(_ id: String, was: BoardDocument.Element?, in document: BoardDocument?, version: MakeStudio.Version?) throws -> JSONValue {
        let number: JSONValue = version.map { .int(Int64($0.n)) } ?? .null, now = document?.element(id)
        var committed: [JSONValue] = [.object(["id": .string(id), "value": number])]
        if input["value"]?.scalarText != nil, let now, let document, let stands = value(of: now, in: document) {
            committed.append(.object(["id": .string("value"), "value": JSONValue(stands)]))
        }
        var answer = PieceChange(ref: ref, id: id, version: version?.n,
            detail: version.map { "\(verb == "put" ? "Put" : verb == "cross" ? "Crossed" : "Removed"): \(id) in \(ref), version \($0.n)." }
                ?? "It already read that way; nothing changed.")
        if verb != "remove", let now { answer.element = JSONValue(PartFace.Value.object(now.fields)) }
        if version != nil, let was, let hand = was.string("changedBy") ?? was.string("by"), hand != by {
            var before = was.fields
            for key in ["id", "type", "by", "changedBy"] { before[key] = nil }
            answer.over = PieceHand(by: hand, was: JSONValue(PartFace.Value.object(before)))
        }
        return try answer.answer(committed: committed)
    }
}
