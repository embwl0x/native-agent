import Foundation
@_exported import NativeAgentShared
import PersistenceCore
// Blueprint: | `PartFace+PacketValidation.swift` | Face packet validation (a view's among it) and argument checks as one walk of the whole proposed face that collects every fault (`PartFace.Faults`) rather than stopping at the first: a part refused for its shape (an unknown key, a missing required field, a value of the wrong kind, the kinds decoding would stop on among them) named at its path with the keys that part takes, a part that is not an object or list skipped alone and no invalid sibling skipping an independent check, then each section the walk found clean decoded apart for a fault only decoding finds (a refused subtree never decoded); `admitted` also gives the first fault's path; `admitting` also refuses a new face's composition block without its payload, so a show, its dry run and a page's admission refuse in one pass |

extension PartFace {
    public static func decode(_ value: JSONValue, documentRead: Bool = false, admitting: Bool = false) throws -> PartFace {
        switch admitted(value, documentRead: documentRead, admitting: admitting) {
        case .success(let face): return face
        case .failure(let faulted): throw faulted.failure
        }
    }

    public static func admitted(_ value: JSONValue, documentRead: Bool = false, admitting: Bool = false) -> Result<PartFace, Faulted> {
        let faults = Faults(face: value)
        let sections = walkFace(value, documentRead: documentRead, admitting: admitting, faults)
        if faults.isEmpty {
            do { return .success(try JSONDecoder().decode(PartFace.self, from: value.serializedData(pretty: false)).naming()) }
            catch { decodeFault(error, at: Path(), faults) }
        }
        for (index, section) in (faults.past ? [] : (sections ?? [])).enumerated() where !faults.meets(Path()["sections"][index]) {
            do { _ = try JSONDecoder().decode(Section.self, from: section.serializedData(pretty: false)) }
            catch { decodeFault(error, at: Path()["sections"][index], faults) }
        }
        if faults.isEmpty { faults.add(Path(), "does not read as a face.") }
        return .failure(faults.refusal)
    }

    private static func walkFace(_ value: JSONValue, documentRead: Bool, admitting: Bool, _ faults: Faults) -> [JSONValue]? {
        let root = Path()
        guard let fields = object(value, keys: ["title", "line", "tone", "sections", "detail", "opened", "columns"], at: root, faults) else { return nil }
        text(fields["title"], at: root["title"], "A face's title is text.", faults)
        text(fields["line"], at: root["line"], "A face's line is text.", faults)
        if let given = fields["tone"], given != .null, given.stringValue.flatMap(Tone.init(rawValue:)) == nil {
            faults.add(root["tone"], "A face's tone is how its line stands: plain, quiet, live, attention, failed or done.")
        }
        var columns: Int64? = 1
        if let given = fields["columns"] {
            columns = given.strictInt64.flatMap { (1...4).contains($0) ? $0 : nil }
            if columns == nil {
                faults.add(root["columns"], "A face's columns is a whole number from 1 to 4: how many equal columns its sections flow into, "
                    + "left to right.")
            }
        }
        if let opened = fields["opened"] {
            let held = opened.objectValue ?? [:]
            let title = held["title"]?.stringValue ?? ""
            let page: Bool = if let link = held["link"]?.stringValue, case .page? = FaceLink(link) { true } else { false }
            if Set(held.keys) != ["link", "title"] || !page || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || title.contains(where: \.isNewline) {
                faults.add(root["opened"], "A face's opened says what the page has open now: exactly a page link (such as "
                    + "page:desk/<item>) and a one-line nonempty title in the user's words.")
            }
        }
        if fields["sections"] == nil { faults.add(root["sections"], "A face has sections.") }
        let sections = fields["sections"].flatMap { list($0, upTo: 64, "sections", at: root["sections"], faults) }
        if let detail = fields["detail"], let held = object(detail, keys: ["of"], at: root["detail"], faults) {
            if held["of"]?.stringValue?.isEmpty != false {
                faults.add(root["detail"]["of"], "A face's detail names its selection section with of.")
            } else if let sections, let of = held["of"]?.stringValue, !sections.contains(where: { $0.objectValue?["id"]?.stringValue == of }) {
                faults.add(root["detail"]["of"], "A face's detail.of names one of its sections.")
            }
        }
        guard let sections else { return nil }
        var ids: Set<String> = []
        var keys: Set<String> = []
        for (index, section) in sections.enumerated() {
            walkSection(section, at: root["sections"][index], documentRead: documentRead, admitting: admitting, columns: columns,
                        ids: &ids, keys: &keys, faults)
        }
        countFaceViews(sections, faults)
        walkGrips(sections, at: root["sections"], faults)
        return sections
    }

    private static func walkSection(_ section: JSONValue, at path: Path, documentRead: Bool, admitting: Bool, columns: Int64?,
                                    ids: inout Set<String>, keys: inout Set<String>, _ faults: Faults) {
        let teach = holds("A section", sectionKeys)
        guard let fields = object(section, keys: bare(sectionKeys), at: path, teach: teach, faults) else { return }
        let named = fields["id"]?.stringValue ?? ""
        if named.isEmpty || !ids.insert(named).inserted {
            faults.add(path["id"], "Face section ids are nonempty and unique.", teach: teach)
        }
        text(fields["title"], at: path["title"], "A section's title is text.", teach: teach, faults)
        text(fields["footer"], at: path["footer"], "A section's footer is text.", teach: teach, faults)
        oneOf(fields["style"], as: Style.self, at: path["style"], "A section's style is list, timeline, flow, values, note or waiting.",
              teach: teach, faults)
        if let span = fields["span"], span.strictInt64.map({ (1...(columns ?? 4)).contains($0) }) != true {
            faults.add(path["span"], "A section's span is a whole number from 1 to its face's columns.", teach: teach)
        }
        if (columns ?? 1) > 1, fields["beside"] != nil {
            faults.add(path["beside"], "This section names beside, but its face has columns, which place its sections side by side; "
                + "drop beside.", teach: teach)
        }
        if let block = fields["block"] {
            if fields["rows"] != nil { faults.add(path["rows"], "A section holds rows or a block, never both.", teach: teach) }
            walkBlock(block, at: path["block"], documentRead: documentRead, admitting: admitting, keys: &keys, faults)
        } else if fields["rows"] == nil {
            faults.add(path["rows"], "A section holds rows or a block.", teach: teach)
        }
        if let folded = fields["folded"], folded.boolValue == nil {
            faults.add(path["folded"], "A section's folded is a Boolean.", teach: teach)
        }
        if let tools = fields["tools"], tools.boolValue == nil {
            faults.add(path["tools"], "A section's tools is a Boolean.", teach: teach)
        }
        if let beside = fields["beside"], beside.stringValue?.isEmpty != false {
            faults.add(path["beside"], "A section's beside is a nonempty string its column neighbours share.", teach: teach)
        }
        var count = 0
        var rowIDs: Set<String> = []
        walkRows(fields["rows"], at: path["rows"], depth: 1, count: &count, ids: &rowIDs, faults)
        if let more = fields["more"], let held = object(more, keys: ["next", "total", "revision", "follows"], at: path["more"], faults) {
            if held["next"]?.stringValue?.isEmpty != false {
                faults.add(path["more"]["next"], "A collection's more.next is a nonempty cursor.", teach: teach)
            }
            if let total = held["total"], total.strictInt64.map({ $0 >= 0 }) != true {
                faults.add(path["more"]["total"], "A collection's total is a nonnegative integer.", teach: teach)
            }
            if let revision = held["revision"], revision.stringValue == nil {
                faults.add(path["more"]["revision"], "A collection's revision is a string.", teach: teach)
            }
            if let follows = held["follows"], follows.boolValue == nil {
                faults.add(path["more"]["follows"], "A collection's more.follows is a Boolean.", teach: teach)
            }
        }
        if let filter = fields["filter"], filter.stringValue == nil {
            faults.add(path["filter"], "A collection's filter is its search field's label.", teach: teach)
        }
        if let revision = fields["revision"], revision.stringValue == nil {
            faults.add(path["revision"], "A collection's revision is a string.", teach: teach)
        }
    }

    private static func walkBlock(_ value: JSONValue, at path: Path, documentRead: Bool, admitting: Bool, keys: inout Set<String>,
                                  _ faults: Faults) {
        let named = value.objectValue?["kind"]?.stringValue ?? ""
        let teach = blockPart(named)
        walkAbout(value.objectValue?["about"], at: path["about"], faults)
        if case .object(let given) = value, compositions.contains(named), admitting || given[named] != nil {
            validateFaceComposition(given, kind: named, at: path, faults)
            if let key = given["key"]?.stringValue, !key.isEmpty, !keys.insert(key).inserted {
                faults.add(path["key"], "Block keys are unique within a face.", teach: teach)
            }
            return
        }
        guard let block = object(value, keys: ["kind", "key", "about", "text", "format", "language", "copy", "leaf", "ref", "alt",
                                               "fields", "submit", "revision", "protected", "receiver", "doors", "cards", "choices", "ids",
                                               "chart", "canvas", "stat", "gauge", "table", "timeline", "view"],
                                 at: path, teach: teach, faults) else { return }
        let kind = block["kind"]?.stringValue ?? ""
        let key = block["key"]?.stringValue ?? ""
        if kind.isEmpty { faults.add(path["kind"], "A block has nonempty kind and key strings.", teach: teach) }
        if key.isEmpty {
            faults.add(path["key"], "A block has nonempty kind and key strings.", teach: teach)
        } else if !keys.insert(key).inserted {
            faults.add(path["key"], "Block keys are unique within a face.", teach: teach)
        }
        if block["leaf"] == .string("table_slice") {
            let alt = block["alt"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if kind != "leaf" || block["ref"] != .string(BoardDocument.tableRef) || alt.isEmpty
                || !Set(block.keys).isSubset(of: ["kind", "key", "about", "leaf", "ref", "alt", "ids"]) {
                faults.add(path, "A table slice is a read-only leaf with key, ref:table, alt and optional ids.", teach: teach)
            }
            for (index, id) in (list(block["ids"], upTo: 64, "table slice ids", at: path["ids"], teach: teach, faults) ?? []).enumerated()
            where id.stringValue.map(Block.isTableSliceID) != true {
                faults.add(path["ids"][index], "A table slice id has 1–40 ASCII letters, digits or hyphens.", teach: teach)
            }
        } else if block["ids"] != nil {
            faults.add(path["ids"], "Element ids belong to a table slice.", teach: teach)
        }
        if let cards = block["cards"], kind != "leaf" || block["leaf"] != .string("board")
            || cards.objectValue?.values.allSatisfy({ $0.objectValue != nil }) != true {
            faults.add(path["cards"], "Board cards are live fact objects keyed by element id.", teach: teach)
        }
        if let choices = block["choices"] {
            if kind != "leaf" || block["leaf"] != .string("board") || block["ref"] != .string("table") {
                faults.add(path["choices"], "Card choices belong to the Desk table.", teach: teach)
            }
            var ids = Set<String>()
            for (index, choice) in (list(choices, upTo: 200, "card choices", at: path["choices"], teach: teach, faults) ?? []).enumerated() {
                let at = path["choices"][index]
                guard let entry = object(choice, keys: ["id", "label", "detail", "item", "piece"], at: at, faults) else { continue }
                let id = entry["id"]?.stringValue ?? ""
                let target = (entry["item"] ?? entry["piece"])?.stringValue ?? ""
                if id.isEmpty || !ids.insert(id).inserted || entry["label"]?.stringValue?.isEmpty != false || entry["detail"]?.stringValue == nil
                    || (entry["item"] == nil) == (entry["piece"] == nil) || target.isEmpty {
                    faults.add(at, "A card choice has an id, label, detail and one item or piece reference.", teach: teach)
                }
            }
        }
        if let text = block["text"], text.stringValue.map({ documentRead || $0.utf8.count <= Block.inlineByteLimit }) != true {
            faults.add(path["text"], "Inline document text is at most 16 KiB; declare its key's read for a longer body.", teach: teach)
        }
        if let format = block["format"], !["plain", "markdown", "code"].contains(where: { format.stringValue == $0 }) {
            faults.add(path["format"], "A document's format is plain, markdown or code.", teach: teach)
        }
        if let language = block["language"], language.stringValue == nil {
            faults.add(path["language"], "A document's language is a string.", teach: teach)
        }
        if let copy = block["copy"], copy.boolValue == nil {
            faults.add(path["copy"], "A document's copy is a Boolean.", teach: teach)
        }
        if let revision = block["revision"], revision.stringValue == nil {
            faults.add(path["revision"], "A block's revision is a string.", teach: teach)
        }
        if kind == "leaf", block["leaf"] != .string(Block.made) {
            if block["leaf"]?.stringValue?.isEmpty != false || block["ref"]?.stringValue?.isEmpty != false || block["alt"]?.stringValue == nil {
                faults.add(path, "A leaf names its leaf kind, owner ref and alt words; made, a row of the newest made pieces, needs neither ref nor alt.", teach: teach)
            }
        } else {
            for field in ["leaf", "ref", "alt"] { text(block[field], at: path[field], "A block's \(field) is text.", teach: teach, faults) }
        }
        if kind == "form" {
            walkForm(block, at: path, teach: teach, faults)
        } else {
            if let protected = block["protected"], protected != .null, protected.boolValue == nil {
                faults.add(path["protected"], "A block's protected is a Boolean.", teach: teach)
            }
            text(block["receiver"], at: path["receiver"], "A block's receiver is text.", teach: teach, faults)
            if let doors = block["doors"], doors != .null, doors.arrayValue?.allSatisfy({ $0.stringValue != nil }) != true {
                faults.add(path["doors"], "A block's doors are door names.", teach: teach)
            }
        }
        if kind == "chart" {
            validateFaceChart(block, at: path, faults)
        } else if block["chart"] != nil {
            faults.add(path["chart"], "A chart belongs to a chart block.", teach: teach)
        }
        if kind == "canvas" {
            validateFaceCanvas(block, at: path, teach: teach, faults)
        } else if block["canvas"] != nil {
            faults.add(path["canvas"], "A canvas belongs to a canvas block.", teach: teach)
        }
        if kind == "view" {
            validateFaceView(block, at: path, faults)
        } else if block["view"] != nil {
            faults.add(path["view"], "A view belongs to a view block: {kind:\"view\", key, view:{src, …}}.")
        }
        for held in compositions.sorted() where held != kind && block[held] != nil {
            faults.add(path[held], "A \(held) belongs to a block of kind \(held): {kind:\"\(held)\", key, \(held):{…}}.")
        }
    }

    private static func walkForm(_ block: [String: JSONValue], at path: Path, teach: String, _ faults: Faults) {
        let protected = block["protected"] == .bool(true)
        if protected {
            let receiver = block["receiver"]?.stringValue ?? ""
            if !receiver.hasPrefix("keyring:") || !Keyring.validName(String(receiver.dropFirst("keyring:".count))) {
                faults.add(path["receiver"], "A protected authored form's receiver is keyring:<name>.", teach: teach)
            }
            if block["doors"] != .array([.string("mac")]) {
                faults.add(path["doors"], "A protected authored form's doors are exactly [mac].", teach: teach)
            }
        } else if block["receiver"] != nil || (block["protected"] != nil && block["protected"] != .bool(false)) {
            faults.add(path[block["receiver"] != nil ? "receiver" : "protected"], "A secret receiver belongs to a protected form.", teach: teach)
        }
        for part in ["fields", "submit"] where block[part] == nil {
            faults.add(path[part], "A form declares fields and submit actions.", teach: teach)
        }
        let fieldTeach = holds("A form field", formFieldKeys)
        var ids: Set<String> = []
        for (index, given) in (list(block["fields"], upTo: 64, "form fields", at: path["fields"], teach: teach, faults) ?? []).enumerated() {
            let at = path["fields"][index]
            guard let field = object(given, keys: bare(formFieldKeys), at: at, teach: fieldTeach, faults) else { continue }
            let id = field["id"]?.stringValue ?? ""
            let kind = field["kind"]?.stringValue ?? ""
            if id.isEmpty || !ids.insert(id).inserted || field["label"]?.stringValue?.isEmpty != false || kind.isEmpty {
                faults.add(at, "Form fields have unique nonempty ids, labels and kinds.", teach: fieldTeach)
            }
            if kind == "secret", field["value"] != nil {
                faults.add(at["value"], "A secret has no value.", teach: fieldTeach)
            }
            if kind == "secret", !protected {
                faults.add(at["kind"], "A secret belongs to a protected form.", teach: fieldTeach)
            }
            if protected, !kind.isEmpty, kind != "secret" {
                faults.add(at["kind"], "A keyring form holds exactly one secret field.", teach: fieldTeach)
            }
            text(field["placeholder"], at: at["placeholder"], "A form field's placeholder is text.", teach: fieldTeach, faults)
            walkOptions(field["options"], upTo: 64, "form options", at: at["options"], teach: fieldTeach, faults)
            if let required = field["required"], required.boolValue == nil {
                faults.add(at["required"], "A form field's required is a Boolean.", teach: fieldTeach)
            }
            for key in ["min", "max", "step"] {
                guard let bound = field[key] else { continue }
                if let number = canvasNumber(bound) {
                    if key == "step", number <= 0 { faults.add(at["step"], "Form bounds are finite and a step is positive.", teach: fieldTeach) }
                } else {
                    faults.add(at[key], "A form field's bounds are finite numbers.", teach: fieldTeach)
                }
            }
        }
        if protected, ids.count != 1 {
            faults.add(path["fields"], "A keyring form holds exactly one secret field.", teach: teach)
        }
        let submitTeach = holds("A form submit action", ["id", "label", "role?", "unavailable?"])
        var submits: Set<String> = []
        for (index, given) in (list(block["submit"], upTo: 4, "form submit actions", at: path["submit"], teach: teach, faults) ?? [])
            .enumerated() {
            let at = path["submit"][index]
            guard let submit = object(given, keys: ["id", "label", "role", "unavailable"], at: at, teach: submitTeach, faults) else { continue }
            let id = submit["id"]?.stringValue ?? ""
            if id.isEmpty || !submits.insert(id).inserted {
                faults.add(at["id"], "Form submit ids are nonempty and unique.", teach: submitTeach)
            }
            walkActionWords(submit, at: at, teach: submitTeach, faults)
        }
        if let doors = block["doors"], let values = list(doors, upTo: 8, "form doors", at: path["doors"], teach: teach, faults),
           values.isEmpty || !values.allSatisfy({ $0.stringValue?.isEmpty == false }) {
            faults.add(path["doors"], "A form's doors are nonempty door names.", teach: teach)
        }
    }

    private static func walkRows(_ value: JSONValue?, at path: Path, depth: Int, count: inout Int, ids: inout Set<String>,
                                 _ faults: Faults) {
        guard value != nil else { return }
        let teach = rowTeach
        guard let items = list(value, upTo: 256, "section rows", at: path, teach: teach, faults) else { return }
        guard items.isEmpty || depth <= 4 else {
            faults.add(path, "Inline rows nest to depth 4; declare an expanding row's read for deeper evidence.", teach: teach)
            return
        }
        for (index, row) in items.enumerated() {
            let at = path[index]
            count += 1
            if count == 257 {
                faults.add(at, "A section holds at most 256 rows including nested rows; use more for a continuation.", teach: teach)
            }
            guard count <= 256 else { return }
            guard let fields = object(row, keys: rowNames, at: at, teach: teach, faults) else { continue }
            let id = fields["id"]?.stringValue ?? ""
            if id.isEmpty || !ids.insert(id).inserted {
                faults.add(at["id"], "Row ids are nonempty and unique within their section, including nested rows.", teach: teach)
            }
            if fields["title"]?.stringValue == nil { faults.add(at["title"], "Every row has a title, as text.", teach: teach) }
            for field in ["detail", "value", "at", "symbol", "open"] {
                text(fields[field], at: at[field], "A row's \(field) is text.", teach: teach, faults)
            }
            oneOf(fields["tone"], as: Tone.self, at: at["tone"], "A row's tone is plain, quiet, attention, failed, done or live.",
                  teach: teach, faults)
            if let ask = fields["ask"] { walkRowAsk(ask, control: fields["control"] != nil, at: at, teach: teach, faults) }
            if let link = fields["open"]?.stringValue, !Self.isLink(link) {
                faults.add(at["open"], "A row opens chat:, message:<chat>/<message>, page:, approval:, card:, dream:, settings:accounts, url:https:// or url:http:// only.", teach: teach)
            }
            walkAbout(fields["about"], at: at["about"], faults)
            if let bare = fields["onlyMarks"], bare.boolValue == nil || fields["control"] == nil {
                faults.add(at["onlyMarks"], "A row's onlyMarks is a Boolean on a row with a control: true leaves the canvas marks whose handle "
                    + "moves it to show it.", teach: teach)
            }
            if let expands = fields["expands"], expands.boolValue == nil {
                faults.add(at["expands"], "A row's expands is a Boolean.", teach: teach)
            }
            if let inline = fields["inline"], inline.boolValue == nil {
                faults.add(at["inline"], "A row's inline is a Boolean: true draws its rows as named controls on its own line.", teach: teach)
            }
            for (number, given) in (list(fields["actions"], upTo: 4, "row actions", at: at["actions"], teach: teach, faults) ?? []).enumerated() {
                let place = at["actions"][number]
                guard let action = object(given, keys: actionNames, at: place, teach: actionTeach, faults) else { continue }
                if action["id"]?.stringValue == nil { faults.add(place["id"], "An action's id is text.", teach: actionTeach) }
                walkActionWords(action, at: place, teach: actionTeach, faults)
                if let aside = action["aside"], aside.boolValue == nil {
                    faults.add(place["aside"], "An action's aside is a Boolean.", teach: actionTeach)
                }
                if let unavailable = action["unavailable"], unavailable.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
                    faults.add(place["unavailable"], "An action's unavailable names its reason.", teach: actionTeach)
                }
            }
            if let control = fields["control"] { walkControl(control, at: at["control"], faults) }
            if let meter = fields["meter"], let bar = object(meter, keys: ["value", "max", "start"], at: at["meter"], faults) {
                let place = at["meter"]
                let value = finite(bar["value"], "A meter's value", at: place["value"], teach: teach, faults)
                let whole = finite(bar["max"], "A meter's max", at: place["max"], teach: teach, faults)
                let start = finite(bar["start"], "A meter's start", at: place["start"], teach: teach, faults) ?? 0
                if let value, let whole {
                    if whole <= 0 || value < 0 || value > whole || start < 0 || start > whole {
                        faults.add(place, "A meter's max is above 0, and its value and start lie between 0 and its max.", teach: teach)
                    }
                } else if bar["value"] == nil || bar["max"] == nil {
                    faults.add(place, "A meter has a value and a max.", teach: teach)
                }
            }
            walkRows(fields["rows"], at: at["rows"], depth: depth + 1, count: &count, ids: &ids, faults)
        }
    }

    private static func walkActionWords(_ action: [String: JSONValue], at path: Path, teach: String, _ faults: Faults) {
        if action["label"]?.stringValue == nil { faults.add(path["label"], "An action's label is its words, as text.", teach: teach) }
        oneOf(action["role"], as: Action.Role.self, at: path["role"], "An action's role is plain, primary or destructive.", teach: teach, faults)
        text(action["unavailable"], at: path["unavailable"], "An action's unavailable names its reason.", teach: teach, faults)
    }

    private static func walkControl(_ value: JSONValue, at path: Path, _ faults: Faults) {
        let teach = holds("A control", ["one of on, options (with selected), text (with placeholder?), number:{value, min?, max?, step?} or date",
                                        "confirm?"])
        guard let fields = object(value, keys: ["on", "options", "selected", "confirm", "text", "placeholder", "number", "date"], at: path,
                                  teach: teach, faults) else { return }
        if let on = fields["on"], on != .null, on.boolValue == nil { faults.add(path["on"], "A switch's on is a Boolean.", teach: teach) }
        for field in ["selected", "confirm", "text", "placeholder"] {
            text(fields[field], at: path[field], "A control's \(field) is text.", teach: teach, faults)
        }
        walkOptions(fields["options"], upTo: 32, "control options", at: path["options"], teach: teach, faults)
        if let number = fields["number"], let bounds = object(number, keys: ["value", "min", "max", "step"], at: path["number"], faults) {
            func numeric(_ key: String) -> Double? {
                finite(bounds[key], "A number control's \(key)", at: path["number"][key], teach: teach, faults)
            }
            let value = numeric("value"), min = numeric("min"), max = numeric("max"), step = numeric("step")
            if let value {
                if min.map({ value < $0 }) == true || max.map({ value > $0 }) == true || step.map({ $0 <= 0 }) == true {
                    faults.add(path["number"], "A number's value lies within its bounds and its step is positive.", teach: teach)
                }
            } else if bounds["value"] == nil {
                faults.add(path["number"]["value"], "A number control has a value.", teach: teach)
            }
        }
        if let date = fields["date"], date.stringValue.flatMap({ UserDisplayFormatters.parseISOTimestamp($0) }) == nil {
            faults.add(path["date"], "A date control holds an ISO 8601 date.", teach: teach)
        }
        if ["on", "options", "text", "number", "date"].filter({ fields[$0] != nil }).count != 1 {
            faults.add(path, "A control holds exactly one switch, choice, text, number or date value.", teach: teach)
        }
    }

    private static func walkOptions(_ value: JSONValue?, upTo most: Int, _ what: String, at path: Path, teach: String, _ faults: Faults) {
        let optionTeach = holds("An option", ["id", "label"])
        for (index, option) in (list(value, upTo: most, what, at: path, teach: teach, faults) ?? []).enumerated() {
            guard let fields = object(option, keys: ["id", "label"], at: path[index], teach: optionTeach, faults) else { continue }
            for key in ["id", "label"] where fields[key]?.stringValue == nil {
                faults.add(path[index][key], "An option's \(key) is text.", teach: optionTeach)
            }
        }
    }

    private static func object(_ value: JSONValue, keys: Set<String>, at path: Path, teach: String? = nil,
                               _ faults: Faults) -> [String: JSONValue]? {
        let taught = teach ?? holds("It", keys.sorted())
        guard case .object(let fields) = value else {
            faults.add(path, "should be an object.", teach: taught)
            return nil
        }
        for key in Set(fields.keys).subtracting(keys).sorted() {
            faults.add(path[key], "is not a field here.", teach: taught, remove: true)
        }
        return fields
    }

    private static func text(_ value: JSONValue?, at path: Path, _ words: String, teach: String? = nil, _ faults: Faults) {
        if let value, value != .null, value.stringValue == nil { faults.add(path, words, teach: teach) }
    }

    private static func oneOf<Kind: RawRepresentable>(_ value: JSONValue?, as _: Kind.Type, at path: Path, _ words: String,
                                                      teach: String?, _ faults: Faults) where Kind.RawValue == String {
        if let value, value != .null, value.stringValue.flatMap({ Kind(rawValue: $0) }) == nil { faults.add(path, words, teach: teach) }
    }

    private static func finite(_ value: JSONValue?, _ what: String, at path: Path, teach: String?, _ faults: Faults) -> Double? {
        guard let value else { return nil }
        guard let number = canvasNumber(value) else {
            faults.add(path, "\(what) is a finite number.", teach: teach)
            return nil
        }
        return number
    }

    private static func list(_ value: JSONValue?, upTo most: Int, _ what: String, at path: Path, teach: String? = nil,
                             _ faults: Faults) -> [JSONValue]? {
        guard let value else { return [] }
        guard case .array(let items) = value, items.count <= most else {
            faults.add(path, "A face's \(what) is a list of at most \(most).", teach: teach)
            return nil
        }
        return items
    }

    private static let sectionKeys = ["id", "title?", "style?", "footer?", "rows?", "folded?", "block?", "more?", "filter?", "revision?",
                                      "beside?", "span?", "tools?"]

    private static func bare(_ keys: [String]) -> Set<String> { Set(keys.map { $0.hasSuffix("?") ? String($0.dropLast()) : $0 }) }
    private static let rowKeys = ["id", "title", "detail?", "value?", "at?", "symbol?", "tone?", "open?", "actions?", "control?",
                                  "rows?", "inline?", "expands?", "meter?", "ask?", "about?", "onlyMarks?"]
    private static let formFieldKeys = ["id", "label", "kind", "value?", "placeholder?", "required?", "options?", "min?", "max?", "step?"]
    private static let actionKeys = ["id", "label", "role?", "unavailable?", "aside?"]

    private static let rowNames = bare(rowKeys), actionNames = bare(actionKeys)
    private static let rowTeach = holds("A row", rowKeys), actionTeach = holds("A row action", actionKeys)

    private static func blockPart(_ kind: String) -> String {
        let known = ["document", "leaf", "form", "chart", "canvas", "view"].contains(kind) || compositions.contains(kind)
        return holds(known ? "A " + kind + " block" : "A block", blockKeys(kind))
    }

    private static func blockKeys(_ kind: String) -> [String] {
        let own: [String] = switch kind {
        case "document": ["text", "format?", "language?", "copy?", "revision?"]
        case "leaf": ["leaf", "ref", "alt", "ids?", "cards?", "choices?", "revision?"]
        case "form": ["fields", "submit", "protected?", "receiver?", "doors?", "revision?"]
        case _ where kind == "chart" || kind == "canvas" || kind == "view" || compositions.contains(kind): [kind]
        default: ["what its kind takes: a document's text, a form's fields and submit, a leaf's leaf, ref and alt, or the object named "
                  + "as its kind (chart, canvas, stat, gauge, table, timeline or view)"]
        }
        return ["kind", "key", "about?"] + own
    }

    private static func decodeFault(_ error: any Error, at root: Path, _ faults: Faults) {
        guard let error = error as? DecodingError else {
            return faults.decoded(root, "does not read as a face.", teach: nil)
        }
        let (tail, why): ([any CodingKey], String) = switch error {
        case .typeMismatch(let type, let context):
            (context.codingPath, type == String.self ? "is no text" : type == Bool.self ? "is no Boolean"
                : type == Double.self || type == Int.self ? "is no number" : "is not the shape it takes")
        case .valueNotFound(_, let context): (context.codingPath, "is empty where a value belongs")
        case .keyNotFound(let key, let context): (context.codingPath + [key], "is missing")
        case .dataCorrupted(let context): (context.codingPath, "does not read as the shape it takes")
        @unknown default: ([], "does not read")
        }
        let path = tail.reduce(root) { path, key in key.intValue.map { path[$0] } ?? path[key.stringValue] }
        var part: String?
        var inside = ""
        var node: JSONValue? = faults.face
        for step in path.steps {
            switch step {
            case .key(let key):
                node = node?.objectValue?[key]
                inside = key
                if key == "block" { part = blockPart(node?.objectValue?["kind"]?.stringValue ?? "") }
            case .index(let index):
                node = node?.arrayValue.flatMap { $0.indices.contains(index) ? $0[index] : nil }
                switch inside {
                case "sections": part = holds("A section", sectionKeys)
                case "rows": part = rowTeach
                case "fields": part = holds("A form field", formFieldKeys)
                case "actions": part = actionTeach
                default: break
                }
                inside = ""
            }
        }
        faults.decoded(path, why + ".", teach: part)
    }

    public struct Keys: Sendable, Equatable {
        public struct KeyAction: Sendable, Equatable {
            public let role: Action.Role
            public let doors: [String]?
            public let call: Call?
            public let open: String?
            public let unavailable: String?
        }
        public struct Key: Sendable, Equatable {
            public let open: String?
            public let actions: [String: KeyAction]
            public let set: Call?
            public let read: Call?
            public let submit: [String: Call]
        }
        public let rows: [String: Key]

        public init(packet: JSONValue) throws {
            func bad(_ detail: String) -> PartCallError {
                PartCallError(code: "bad_packet", message: "A page packet's keys map each row key to {open?, actions?: [{id, role?, doors?, "
                    + "call?: {action, args?}, open?, unavailable?}], set?: {action, args?}, read?: {action, args?}, submit?: {id:{action,args?}}}: " + detail)
            }
            func call(_ value: JSONValue, _ what: String) throws -> Call {
                guard case .object(let fields) = value, Set(fields.keys).isSubset(of: ["action", "args"]),
                      case .string(let action)? = fields["action"], !action.trimmingCharacters(in: .whitespaces).isEmpty else {
                    throw bad("\(what) is not {action, args?}.")
                }
                guard action != Ask.action, action != About.action else { throw bad("\(what) calls \(action), which only the user's own tap or pointing makes.") }
                guard let args = fields["args"] else { return Call(action) }
                guard case .object(let named) = args else { throw bad("\(what).args is not an object.") }
                return Call(action, named.mapValues(PartFace.Value.init))
            }
            guard case .object(let fields) = packet else { throw bad("the packet is not an object.") }
            guard let declared = fields["keys"] else { rows = [:]; return }
            guard case .object(let keys) = declared else { throw bad("keys is not an object.") }
            var rows: [String: Key] = [:]
            for (key, value) in keys {
                guard !key.isEmpty, case .object(let entry) = value, Set(entry.keys).isSubset(of: ["open", "actions", "set", "read", "submit"]) else {
                    throw bad("\(key) is not one.")
                }
                var open: String?
                if let link = entry["open"] {
                    guard case .string(let text) = link, PartFace.isLink(text) else { throw bad("\(key).open is not a link a row may hold.") }
                    open = text
                }
                var actions: [String: KeyAction] = [:]
                if let list = entry["actions"] {
                    guard case .array(let items) = list else { throw bad("\(key).actions is not a list.") }
                    for item in items {
                        guard case .object(let action) = item, Set(action.keys).isSubset(of: ["id", "role", "doors", "call", "open", "unavailable"]),
                              case .string(let id)? = action["id"], !id.isEmpty, id != Ask.action else {
                            throw bad("\(key).actions holds {id, role?, doors?, call?, open?, unavailable?} only, and no action is named \(Ask.action).")
                        }
                        var doors: [String]?
                        if let named = action["doors"] {
                            let list = named.arrayValue ?? []
                            let names = list.compactMap(\.stringValue)
                            guard !names.isEmpty, names.count == list.count else {
                                throw bad("\(key).\(id).doors is a nonempty list of door names.")
                            }
                            doors = names
                        }
                        let made = try action["call"].map { try call($0, "\(key).\(id).call") }
                        var place: String?
                        if let link = action["open"] {
                            guard case .string(let text) = link, PartFace.isLink(text) else { throw bad("\(key).\(id).open is not a link.") }
                            place = text
                        }
                        guard (made == nil) != (place == nil) else { throw bad("\(key).\(id) has exactly one of call and open.") }
                        actions[id] = KeyAction(role: action["role"]?.stringValue.flatMap(Action.Role.init(rawValue:)) ?? .plain,
                            doors: doors, call: made, open: place, unavailable: try action["unavailable"].map { value in
                                guard case .string(let reason) = value, !reason.isEmpty else { throw bad("\(key).\(id).unavailable needs a reason.") }
                                return reason
                            })
                    }
                }
                let set = try entry["set"].map { try call($0, "\(key).set") }
                var submit: [String: Call] = [:]
                if let declared = entry["submit"] {
                    guard case .object(let calls) = declared else { throw bad("\(key).submit is not an object.") }
                    for (id, value) in calls {
                        guard !id.isEmpty else { throw bad("\(key).submit has an empty id.") }
                        submit[id] = try call(value, "\(key).submit.\(id)")
                    }
                }
                rows[key] = Key(open: open, actions: actions, set: set, read: try entry["read"].map { try call($0, "\(key).read") }, submit: submit)
            }
            self.rows = rows
        }
    }

    public func bound(to keys: Keys, levers: [Section], keyLevers: [Section] = []) throws -> PartFace {
        let leverRows = Set(levers.flatMap(\.allRows).map(\.id) + levers.compactMap(\.block).map(\.key))
        let keyedRows = keyLevers.flatMap(\.allRows).map { ($0.id, Set(($0.actions ?? []).map(\.id))) }
        let keyedForms = keyLevers.compactMap(\.block).map { ($0.key, Set(($0.submit ?? []).map(\.id))) }
        let keyed = Dictionary(keyedRows + keyedForms, uniquingKeysWith: { $0.union($1) })
        if let key = keys.rows.keys.sorted().first(where: { leverRows.contains($0) }) {
            throw PartCallError(code: "bad_packet", message: "The packet declares \(key), a lever's key; levers are drawn by the stem only.")
        }
        for (key, entry) in keys.rows.sorted(by: { $0.key < $1.key }) {
            let held = (keyed[key] ?? []).intersection(Set(entry.actions.keys))
            guard held.isEmpty else {
                throw PartCallError(code: "bad_packet", message: "The packet declares \(key)'s " + held.sorted().joined(separator: ", ")
                    + ", which its key lever holds; the stem draws it.")
            }
        }
        for row in allRows {
            guard !leverRows.contains(row.id) else {
                throw PartCallError(code: "bad_face", message: "Row \(row.id) takes a lever's id; the stem draws that lever itself.")
            }
            guard row.open != nil || row.actions?.isEmpty == false || row.control != nil || row.expands == true else { continue }
            guard let key = keys.rows[row.id] else {
                throw PartCallError(code: "bad_face", message: "Row \(row.id) leads or acts, but its page's packet declares no key \(row.id).")
            }
            if let open = row.open, open != key.open {
                throw PartCallError(code: "bad_face", message: "Row \(row.id) leads to \(open); its key leads to \(key.open ?? "nothing").")
            }
            for action in row.actions ?? [] {
                guard keyed[row.id]?.contains(action.id) != true else {
                    throw PartCallError(code: "bad_face", message: "Row \(row.id) offers \(action.id), the user's lever on that key; the stem draws it.")
                }
                guard let declared = key.actions[action.id] else {
                    throw PartCallError(code: "bad_face", message: "Row \(row.id) offers \(action.id), which its key does not declare.")
                }
                guard declared.role != .destructive || action.role == .destructive else {
                    throw PartCallError(code: "bad_face", message: "Row \(row.id) offers \(action.id) without the destructive role its key declares.")
                }
            }
            guard row.control == nil || key.set != nil else {
                throw PartCallError(code: "bad_face", message: "Row \(row.id) holds a control its key does not declare (set).")
            }
            guard row.expands != true || key.read != nil else {
                throw PartCallError(code: "bad_face", message: "Expanding row \(row.id) has no packet-owned read.")
            }
        }
        for section in sections where section.more != nil {
            guard !leverRows.contains(section.id), keys.rows[section.id]?.read != nil else {
                throw PartCallError(code: "bad_face", message: "Collection \(section.id) has no packet-owned read outside the user's levers.")
            }
        }
        for block in sections.compactMap(\.block) {
            guard !leverRows.contains(block.key) else {
                throw PartCallError(code: "bad_face", message: "Document \(block.key) takes a lever's key.")
            }
            if block.kind == "document", block.text == nil, keys.rows[block.key]?.read == nil {
                throw PartCallError(code: "bad_face", message: "Document \(block.key) has no inline text and its packet declares no read.")
            }
            if block.kind == "form" {
                for submit in block.submit ?? [] {
                    guard keys.rows[block.key]?.submit[submit.id] != nil, keyed[block.key]?.contains(submit.id) != true else {
                        throw PartCallError(code: "bad_face",
                            message: "Form \(block.key)'s submit \(submit.id) has no packet-owned call outside the user's levers.")
                    }
                    if block.protected == true {
                        guard let call = keys.rows[block.key]?.submit[submit.id], call.action == block.receiver, call.args.isEmpty else {
                            throw PartCallError(code: "bad_face", message: "A keyring submit calls its exact keyring:<name> receiver without arguments.")
                        }
                    }
                }
            }
        }
        var bound = self
        bound.sections = sections.map { section in
            var bound = section
            if let block = section.block {
                var held = block
                held.read = keys.rows[block.key]?.read
                if block.kind == "form" {
                    held.submit = block.submit?.map { submit in
                        Action(id: submit.id, label: submit.label, role: submit.role, doors: block.doors,
                               call: keys.rows[block.key]?.submit[submit.id], unavailable: submit.unavailable)
                    }
                }
                bound.block = held
            }
            if var more = section.more {
                more.read = keys.rows[section.id]?.read
                bound.more = more
            }
            func bind(_ row: Row) -> Row {
                var bound = row
                bound.rows = row.rows?.map(bind)
                guard let key = keys.rows[row.id] else { return bound }
                let actions = row.actions?.map { action -> Action in
                    let declared = key.actions[action.id]
                    return Action(id: action.id, label: action.label, role: action.role, doors: declared?.doors, call: declared?.call,
                        open: declared?.open, unavailable: declared?.unavailable ?? action.unavailable, aside: action.aside)
                }
                let control = row.control.map { control in
                    var bound = control
                    bound.call = key.set
                    return bound
                }
                bound.actions = actions
                bound.control = control
                bound.read = key.read
                return bound
            }
            bound.rows = section.rows.map(bind)
            return bound
        }
        return try bound.checkingGrips().bindingAsks().bindingHandles()
    }
}
