import NativeAgentShared
import Foundation
import CoreGraphics
import NativeAgentCore
import PersistenceCore
import DeskCore
import SenseCore
import MacNerves
import ProviderRouting
// Blueprint: | `ToolDispatcher+TableChange.swift` | Checked board edits and placement |

extension ToolDispatcher {

    func tableChange(verb: String, ref: String, input: [String: JSONValue], by: String, contact: Bool = false,
                     land: ((() throws -> JSONValue) throws -> JSONValue)? = nil) async throws -> JSONValue {
        @Sendable func failure(_ reason: String, _ detail: String) -> JSONValue {
            ChatToolOutcome.refusedBeforeRunning(.object(["status": .string("failed"), "reason": .string(reason), "detail": .string(detail)]))
        }
        let studio = MakeStudio(dataRoot: dataRoot)
        let noun = ref == MakeStudio.tableRef ? "table" : "board"
        if ref != MakeStudio.tableRef, input["item"] != nil || input["piece"] != nil {
            return failure("invalid_input", "Desk item and piece cards belong on the table. Nothing changed.")
        }
        let anchors = contact ? [] : BoardGeometry.Anchor.allCases.filter { input[$0.rawValue] != nil }
        guard anchors.count <= 1, anchors.isEmpty || (verb == "put" && input["x"] == nil && input["y"] == nil) else {
            return failure("invalid_input", "Pass either explicit x/y or one of beside, after, under, inside or cluster. Nothing changed.")
        }
        let anchor = anchors.first
        let anchorIDs: [String]
        if anchor == .cluster {
            guard let ids = input["cluster"]?.arrayValue, (1...32).contains(ids.count),
                  ids.allSatisfy({ $0.stringValue?.isEmpty == false }) else {
                return failure("invalid_input", "cluster needs 1–32 element ids. Nothing changed.")
            }
            anchorIDs = ids.compactMap(\.stringValue)
        } else if let anchor {
            guard let named = input[anchor.rawValue]?.stringValue, !named.isEmpty else {
                return failure("invalid_input", "\(anchor.rawValue) needs an element id. Nothing changed.")
            }
            anchorIDs = [named]
        } else { anchorIDs = [] }
        let gap: Double
        if !contact, let supplied = input["gap"] {
            guard let anchor, anchor != .inside, let number = supplied.numberValue(coercingStrings: false, finiteOnly: true),
                  (0...400).contains(number) else {
                return failure("invalid_input", "gap needs beside, after, under or cluster and a number from 0 through 400. Nothing changed.")
            }
            gap = number
        } else { gap = 24 }
        let keys = ["id", "type", "x", "y", "w", "h", "text", "color", "kind", "size", "from", "to", "fromSide", "toSide",
                    "label", "points", "width", "item", "piece"]
        if let key = input.keys.sorted().first(where: {
            !keys.contains($0) && $0 != anchor?.rawValue && (contact || ($0 != "gap" && $0 != "if_text" && $0 != "crossed"))
                && (contact || ($0 != "verb" && !$0.hasPrefix("__")))
        }) {
            return failure("invalid_input", "Unknown field \(key). Nothing changed.")
        }
        var fields = input.filter { keys.contains($0.key) }
        func placed(_ value: JSONValue?) -> Bool {
            switch value {
            case .int(let number)?: return number.magnitude <= 1_000_000
            case .double(let number)?: return number.isFinite && number.magnitude <= 1_000_000
            default: return false
            }
        }
        for key in fields.keys.sorted() {
            switch key {
            case "x", "y", "w", "h", "width":
                guard placed(fields[key]) else {
                    return failure("invalid_input", "\(key) must be a number within a million points of the table's origin. Nothing changed.")
                }
            case "points":
                guard case .array(let points)? = fields[key], points.count <= 1_000, points.count.isMultiple(of: 2),
                      points.allSatisfy({ placed($0) }) else {
                    return failure("invalid_input", "points must be an even array of at most 1,000 numbers, each within a million. Nothing changed.")
                }
            default:
                guard let text = fields[key]?.stringValue, text.count <= 2_000 else {
                    return failure("invalid_input", "\(key) must be a string of at most 2,000 characters. Nothing changed.")
                }
            }
        }
        if contact, let type = fields["type"]?.stringValue, !["shape", "text", "container", "arrow", "stroke"].contains(type) {
            return failure("invalid_input", "type must be shape, text, container, arrow or stroke. Nothing changed.")
        }
        if let color = fields["color"]?.stringValue, BoardDocument.PaintColor(name: color) == nil {
            let names = BoardDocument.PaintColor.acceptedNames.joined(separator: ", ")
            return failure("invalid_input", "color \(color) is not drawn. Colors are \(names). Nothing changed.")
        }
        if verb == "put", fields["item"] != nil, fields["piece"] != nil {
            return failure("invalid_input", "item and piece cannot both be set on a card. Nothing changed.")
        }
        let id = fields.removeValue(forKey: "id")?.stringValue
        let opening = input["if_text"]?.stringValue
        if input["if_text"] != nil, opening == nil || id == nil || (verb == "put" && (fields["text"] == nil || fields["type"] != nil)) {
            return failure("invalid_input", "if_text requires a text edit, crossing or removal of an existing element. Nothing changed.")
        }
        let meantCrossed: Bool?
        switch input["crossed"] {
        case nil: meantCrossed = nil
        case .bool(let crossed)? where verb == "cross": meantCrossed = crossed
        default: return failure("invalid_input", "crossed is true or false and belongs to piece.cross. Nothing changed.")
        }
        @Sendable func reads(_ stored: String, as opening: String) -> Bool {
            stored.utf8.elementsEqual(opening.utf8) || NativeAppSecretRedactor.redactText(stored).utf8.elementsEqual(opening.utf8)
        }
        if input["id"] != nil {
            guard let id, !id.isEmpty, id.count <= 40, id.allSatisfy({
                ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "-"
            }) else {
                return failure("invalid_input", "id must contain 1–40 letters, digits or hyphens. Nothing changed.")
            }
        }
        if verb == "put", fields["type"] == nil, id == nil {
            return failure("invalid_input", "A new element needs its type; changing fields needs an id. Nothing changed.")
        }
        if verb == "put", fields["type"] == nil, fields["item"] != nil || fields["piece"] != nil {
            return failure("invalid_input", "item or piece is set only when an element is created. Nothing changed.")
        }
        if anchor != nil, let type = fields["type"]?.stringValue {
            guard ["shape", "text", "container"].contains(type) else {
                return failure("invalid_input", "An anchor can place a shape, text or container. Nothing changed.")
            }
            guard type == "shape" || (fields["item"] == nil && fields["piece"] == nil) else {
                return failure("invalid_input", "An item or piece card needs type shape. Nothing changed.")
            }
        }
        if verb == "put", let type = fields["type"]?.stringValue {
            let required: [String]
            switch type {
            case "shape", "container": required = anchor == nil ? ["x", "y", "w", "h"] : []
            case "text": required = anchor == nil ? ["x", "y"] : []
            case "arrow": required = ["from", "to"]
            case "stroke": required = ["x", "y", "points"]
            default: required = []
            }
            let missing = required.filter { fields[$0] == nil }
            guard missing.isEmpty else {
                return failure("invalid_input", "A new \(type) needs \(missing.joined(separator: ", ")). Nothing changed.")
            }
        }
        let absoluteDeskState: DeskState?
        if anchor == nil, let named = fields["item"]?.stringValue {
            let deskState = try await deskStore().liveState()
            guard let item = try deskState.matching(named).first else {
                return failure("invalid_item", "No Desk item matches \(named). Nothing changed.")
            }
            guard !contact || deskState.board.items.contains(where: { $0.handle == item.handle && !$0.status.isTerminal }) else {
                return failure("not_on_the_table", "Only an open board item can be placed on the table. Nothing changed.")
            }
            fields["item"] = .string(item.handle)
            absoluteDeskState = deskState
        } else { absoluteDeskState = nil }
        if anchor == nil, let address = fields["piece"]?.stringValue {
            guard let ref = DeskPiece.makeRef(address: address), MakeStudio.isRef(ref),
                  try studio.readMeta(ref)?.versions.isEmpty == false else {
                return failure("invalid_piece", "piece must name a retained Make version as make:<ref>. Nothing changed.")
            }
        }
        if contact, let address = fields["piece"]?.stringValue {
            let state = try await deskStore().liveState()
            guard DeskPiece.onTable(state).contains(where: { DeskPiece.makeRef($0.ref) == DeskPiece.makeRef(address: address) }) else {
                return failure("not_on_the_table", "Only a piece on an open board item can be placed on the table. Nothing changed.")
            }
        }
        let values = fields.mapValues(PartFace.Value.init)
        let chosen = try await deskStore().chosenVersions()
        @Sendable func apply(_ deskState: DeskState? = nil, names: [String: String] = [:]) throws -> JSONValue {
            func framed(_ frame: CGRect) -> PieceFrame { PieceFrame(x: frame.minX, y: frame.minY, w: frame.width, h: frame.height) }
            func frameWords(_ frame: CGRect) -> String {
                "at (\(frame.minX), \(frame.minY)), \(frame.width)×\(frame.height)"
            }
            var changedID = id ?? ""
            var answer: JSONValue?
            var geometry: CGRect?
            var grownContainer: (id: String, frame: CGRect)?
            var over: PieceHand?
            var endpoints: (from: PartFace.Value?, to: PartFace.Value?)?
            let version = try studio.change(ref, by: by, keeping: chosen) { document in
                let existing = id.flatMap(document.element)
                if let id, existing == nil, verb != "put" || values["type"] == nil {
                    answer = failure("not_found", "No element on the \(noun) is called \(id). Nothing changed."); return false
                }
                if verb == "put", values["type"] != nil, let id, existing != nil {
                    answer = failure("exists", "An element on the \(noun) is already called \(id). Nothing changed."); return false
                }
                if contact, verb == "remove" || (verb == "put" && values["type"] == nil),
                   id != nil, existing?.string("by") != by {
                    answer = failure("not_yours", "Only elements signed by the contact's identity can be changed or removed. Nothing changed.")
                    return false
                }
                if contact, verb == "remove", let id, document.elements.contains(where: {
                    $0.type == "arrow" && ($0.string("from") == id || $0.string("to") == id) && $0.string("by") != by
                }) { answer = failure("not_yours", "An attached arrow belongs to another hand. Nothing changed."); return false }
                if verb != "put", let id, let marked = existing {
                    if let handle = marked.string("item"), !contact {
                        let task = deskState?.items.first { $0.handle == handle }
                        if let opening, task.map({ reads($0.title, as: opening) }) != true {
                            answer = failure("table_text_changed", "This card's task changed after it was read. Nothing changed.")
                            return false
                        }
                        if verb == "cross" {
                            guard meantCrossed != false else {
                                answer = failure("invalid_input", "A Desk task isn't reopened by uncrossing its card. Nothing changed.")
                                return false
                            }
                            if task?.status.isTerminal == true {
                                answer = try PieceChange(ref: ref, id: id, version: nil, detail: "The task on card \(id) is already closed.").answer(committed: [])
                            } else {
                                var crossing: [String: JSONValue] = ["crossed_item": .string(handle)]
                                if let task, opening != nil { crossing["expected_updated_at"] = .string(task.updatedAt) }
                                answer = .object(crossing)
                            }
                            return false
                        }
                    } else if let opening, !reads(marked.string("text") ?? "", as: opening) {
                        answer = failure("table_text_changed", "The words on this mark changed after they were read. Nothing changed.")
                        return false
                    }
                }
                if !contact, let stood = existing, let hand = stood.string("changedBy") ?? stood.string("by"), hand != by {
                    over = PieceHand(by: hand, was: verb == "cross" ? nil : stood.string("text").map(JSONValue.string))
                }
                if verb == "remove" { return id.map { document.remove($0) } ?? false }
                if verb == "cross" {
                    guard let index = document.elements.firstIndex(where: { $0.id == id }) else { return false }
                    let crossed = document.elements[index].fields["crossed"] == .bool(true)
                    if document.elements[index].string("item") != nil {
                        guard !crossed || document.elements[index].string("crossedBy") == by else {
                            answer = failure("not_yours", "Only the contact's own cross can be taken back. Nothing changed."); return false
                        }
                        document.elements[index].fields["crossed"] = crossed ? nil : .bool(true)
                        document.elements[index].fields["crossedBy"] = crossed ? nil : .string(by)
                        return true
                    }
                    let meant = meantCrossed ?? !crossed
                    guard meant != crossed else { return false }
                    document.elements[index].fields["crossed"] = .bool(meant)
                    return true
                }
                var element = existing ?? BoardDocument.Element([:])
                if let opening, !(element.string("text") ?? "").utf8.elementsEqual(opening.utf8) {
                    answer = failure("table_text_changed", "The stored note text differs from the opening text. The original note was preserved.")
                    return false
                }
                if let id { element.fields["id"] = .string(id) }
                for (key, value) in values { element.fields[key] = value }
                if values["item"] != nil { element.fields["piece"] = nil }
                if values["piece"] != nil { element.fields["item"] = nil }
                let linked = element.string("item") != nil || element.string("piece") != nil
                if by != "owner", values["color"] != nil, linked || !BoardPainter.colorElementTypes.contains(element.type) {
                    let types = BoardPainter.colorElementTypes.joined(separator: ", ")
                    answer = failure("invalid_input", "color is drawn on \(types), excluding linked cards. Nothing changed.")
                    return false
                }
                if by != "owner", let kind = values["kind"]?.stringValue,
                   linked || element.type != "shape" || !BoardPainter.shapeKinds.contains(kind) {
                    let kinds = BoardPainter.shapeKinds.joined(separator: ", ")
                    answer = failure("invalid_input", "kind is \(kinds), on a shape without an item or piece. A linked card draws itself. Nothing changed.")
                    return false
                }
                if linked {
                    guard element.type == "shape" else {
                        answer = failure("invalid_input", "An item or piece card needs type shape. Nothing changed."); return false
                    }
                    if let piece = values["piece"]?.stringValue, let ref = DeskPiece.makeRef(address: piece),
                       let version = try studio.readMeta(ref)?.versions.last, version.jobID != nil || version.madeBy != nil {
                        guard !contact else {
                            answer = failure("promotion_required", "Only the user or the agent can promote a job artifact. Nothing changed.")
                            return false
                        }
                        guard let job = try version.jobID.map({ try AgentJobStore(dataRoot: dataRoot).job($0) }),
                              job.provenance.peerID == version.peerID,
                              job.deliverables.contains(where: { $0.ref == ref && $0.version == version.n }) else {
                            answer = failure("invalid_piece", "The job did not attest this Make ref and version as its deliverable. Nothing changed.")
                            return false
                        }
                        let file = studio.url(ref, version)
                        guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                            answer = failure("invalid_piece", "The credited Make version must be a regular file. Nothing changed.")
                            return false
                        }
                        element.fields["madeVersion"] = .int(Int64(version.n))
                    }
                    let allowed = ["id", "type", "x", "y", "w", "h", "item", "piece", "by", "changedBy", "crossed", "crossedBy", "madeVersion"]
                    element.fields = element.fields.filter { allowed.contains($0.key) }
                }
                let items = deskState.map {
                    Dictionary($0.items.map { ($0.handle, $0) }, uniquingKeysWith: { first, _ in first })
                }
                var grown: BoardDocument.Element?
                if let anchor {
                    do {
                        let resolved = anchorIDs.compactMap(document.element)
                        if resolved.count != anchorIDs.count {
                            let missing = Set(anchorIDs).subtracting(resolved.map(\.id)).sorted()
                            let detail = missing.count == 1 ? "No element on the \(noun) is called \(missing[0])."
                                : "No elements on the \(noun) match \(missing.joined(separator: ", "))."
                            answer = failure("not_found", detail + " Nothing changed.")
                            return false
                        }
                        if let named = values["item"]?.stringValue {
                            guard let deskState else {
                                answer = failure("board_changed", "A linked card needs a current Desk read. Nothing changed."); return false
                            }
                            guard let item = try deskState.matching(named).first else {
                                answer = failure("invalid_item", "No Desk item matches \(named). Nothing changed."); return false
                            }
                            element.fields["item"] = .string(item.handle)
                        }
                        grown = try Self.placeOnTable(&element, relativeTo: anchor, anchors: resolved,
                            gap: gap, in: document, items: items, names: names, metadata: studio.readMeta, described: studio.described,
                            by: by, fields: values, usesGap: input["gap"] != nil)
                    } catch let error as ToolFailureError {
                        answer = failure(error.code ?? "invalid_input", error.message)
                        return false
                    } catch {
                        answer = failure("invalid_input", error.localizedDescription + " Nothing changed.")
                        return false
                    }
                }
                let grownIndex = grown.flatMap { update in document.elements.firstIndex { $0.id == update.id } }
                if !contact, verb == "put", ["shape", "container", "text"].contains(element.type) {
                    let facts = Self.tableCardFacts(element, items: items, metadata: studio.readMeta, described: studio.described)
                    let card = PartFace.Value(NativeAgentEngine.named(.object(facts), names))
                    let layout = BoardGeometry(cards: [element.id: card], textScale: BoardGeometry.macTextScale)
                    guard let rect = layout.tableBounds(element) else {
                        answer = failure("invalid_input", "The placed element needs a readable frame. Nothing changed."); return false
                    }
                    geometry = rect
                    if let grown, let grownIndex, document.elements[grownIndex] != grown, let frame = layout.tableBounds(grown) {
                        grownContainer = (grown.id, frame)
                    }
                } else if !contact, verb == "put", element.type == "arrow" {
                    endpoints = (element.fields["from"], element.fields["to"])
                }
                if let grown, let grownIndex {
                    document.elements[grownIndex] = grown
                }
                if let id, let index = document.elements.firstIndex(where: { $0.id == id }) {
                    guard document.elements[index] != element else { return grown != nil }
                    document.elements[index] = element
                } else { changedID = document.add(element.fields) }
                return true
            }?.version
            if let answer { return answer }
            var receipt = PieceChange(ref: ref, id: changedID, version: version?.n,
                detail: version.map { "\(noun.capitalized) \(verb): \(changedID), version \($0.n)." } ?? "No change on the \(noun).", over: over)
            if let geometry {
                receipt.geometry = framed(geometry)
                if let version {
                    var detail = "\(noun.capitalized) put: \(changedID) \(frameWords(geometry)), version \(version.n)."
                    if let grownContainer {
                        receipt.grownContainer = GrownContainer(id: grownContainer.id, geometry: framed(grownContainer.frame))
                        detail += " Container \(grownContainer.id) grew and is now \(frameWords(grownContainer.frame))."
                    }
                    receipt.detail = detail
                }
            } else if let version, let endpoints {
                func endpointWords(_ value: PartFace.Value?) -> String {
                    guard let value else { return "unset" }
                    guard let id = value.stringValue else { return "invalid endpoint ID" }
                    if id.isEmpty { return "unset" }
                    return PartFace.Block.isTableSliceID(id) ? id : "invalid endpoint ID"
                }
                receipt.detail = "\(noun.capitalized) put: \(changedID) from \(endpointWords(endpoints.from)) to \(endpointWords(endpoints.to)), version \(version.n)."
            }
            return try receipt.answer(committed: [.object(["id": .string(changedID), "value": version.map { .int(Int64($0.n)) } ?? .null])])
        }
        do {
            if let land { return try land { try apply() } }
            @Sendable func applyWithDesk(names: [String: String] = [:]) async throws -> JSONValue {
                let store = deskStore()
                return try await DurableFiles.withFileLock(store.opsPath) {
                    let state = try await store.liveState()
                    try Task.checkCancellation()
                    return try apply(state, names: names)
                }
            }
            if verb != "put", opening != nil || meantCrossed != nil {
                return try await applyWithDesk()
            }
            if anchor != nil {
                let newest = try studio.readMeta(ref)?.versions.last
                let board = try newest.map { try studio.board(ref, $0) } ?? BoardDocument()
                let moving = values["type"] == nil ? id.flatMap(board.element) : nil
                let anchors = anchorIDs.compactMap(board.element)
                let frameIDs = Self.tableAnchorFrameIDs(anchors, cluster: anchor == .cluster)
                if frameIDs.contains(where: { board.element($0)?.string("item") != nil })
                    || moving?.string("item") != nil || values["item"] != nil {
                    let names = try AgentPeerStore(dataRoot: dataRoot).list().reduce(into: [String: String]()) { $0["peer:" + $1.id] = $1.name }
                    return try await applyWithDesk(names: names)
                }
            }
            if !contact, verb == "put", anchor == nil {
                let state = if values["type"] == nil { try? await deskStore().liveState() } else { absoluteDeskState }
                try Task.checkCancellation()
                let names = state == nil ? [:] : (try? AgentPeerStore(dataRoot: dataRoot).list())?.reduce(into: [String: String]()) {
                    $0["peer:" + $1.id] = $1.name
                } ?? [:]
                return try apply(state, names: names)
            }
            return try apply()
        } catch let refusal as MakeStudio.Refusal where refusal.reason == "board_too_large" {
            return failure(refusal.reason, refusal.message)
        }
    }

    private static func tableAnchorFrameIDs(_ anchors: [BoardDocument.Element], cluster: Bool) -> Set<String> {
        Set(anchors.flatMap { anchor in
            cluster && anchor.type == "arrow" ? [anchor.id] + ["from", "to"].compactMap(anchor.string) : [anchor.id]
        })
    }

    private static func placeOnTable(_ element: inout BoardDocument.Element, relativeTo relation: BoardGeometry.Anchor,
                                     anchors: [BoardDocument.Element], gap: CGFloat, in document: BoardDocument,
                                     items: [String: DeskItem]?, names: [String: String], metadata: (String) throws -> MakeStudio.Meta?,
                                     described: MakeStudio.Describes, by: String, fields: [String: PartFace.Value], usesGap: Bool) throws(ToolFailureError)
        -> BoardDocument.Element? {
        func refuse(_ detail: String, code: String = "invalid_input") -> ToolFailureError {
            ToolFailureError(detail + " Nothing changed.", effects: .none, code: code)
        }
        func fits(_ rect: CGRect) -> Bool {
            [rect.minX, rect.minY, rect.width, rect.height].allSatisfy { $0.isFinite && abs($0) <= 1_000_000 }
                && rect.width > 0 && rect.height > 0
        }
        let anchorIDs = tableAnchorFrameIDs(anchors, cluster: relation == .cluster)
        guard let anchor = anchors.first, ["shape", "container", "text"].contains(element.type), !anchorIDs.contains(element.id) else {
            throw refuse("An anchor must place a shape, text or container relative to a different element.")
        }
        if relation == .inside, anchor.type != "container" {
            throw refuse("inside requires a container element id.")
        }
        let wrapping = relation == .cluster && element.type == "container"
        if wrapping, usesGap { throw refuse("A cluster container uses fixed padding. Omit gap to wrap its elements.") }
        let others = document.elements.filter { $0.id != element.id && ["shape", "container", "text", "stroke"].contains($0.type) }
        var cards: [String: PartFace.Value] = [:]
        for card in others + [element] where card.type == "shape" {
            let relevant = anchorIDs.contains(card.id) || card.id == element.id
            if let handle = card.string("item") {
                if relevant, items?[handle] == nil {
                    if items == nil { throw refuse("A linked card needs a current Desk read.", code: "board_changed") }
                    throw refuse("No current Desk item supplies the title of card \(card.id).", code: "invalid_item")
                }
                if items == nil {
                    cards[card.id] = .object(["title": .string("")])
                    continue
                }
            }
            guard card.string("item") != nil || card.string("piece") != nil else { continue }
            let facts = tableCardFacts(card, items: items, metadata: metadata, described: described)
            if relevant, card.string("piece") != nil, facts["version"] == nil {
                throw refuse("The linked piece must have readable Make metadata and a retained version.", code: "invalid_piece")
            }
            cards[card.id] = PartFace.Value(NativeAgentEngine.named(.object(facts), names))
        }
        let geometry = BoardGeometry(cards: cards, textScale: BoardGeometry.macTextScale)
        var anchorFrame = CGRect.null
        for member in anchors {
            if relation == .cluster, let arrow = geometry.arrowLine(member, in: document) {
                let frame = CGRect(x: min(arrow.start.x, arrow.end.x), y: min(arrow.start.y, arrow.end.y),
                                   width: abs(arrow.end.x - arrow.start.x), height: abs(arrow.end.y - arrow.start.y))
                guard [frame.minX, frame.minY, frame.width, frame.height].allSatisfy(\.isFinite) else {
                    throw refuse("Element \(member.id) has no readable frame.")
                }
                anchorFrame = anchorFrame.union(frame)
            } else if let frame = geometry.tableBounds(member), relation == .cluster || member.type != "stroke" || !frame.isEmpty {
                anchorFrame = anchorFrame.union(frame)
            } else {
                throw refuse("Element \(member.id) has no readable frame.")
            }
        }
        if wrapping {
            let x = (anchorFrame.minX - 24).rounded(.down), y = (anchorFrame.minY - 44).rounded(.down)
            let frame = CGRect(x: x, y: y, width: (anchorFrame.maxX + 24).rounded(.up) - x,
                               height: (anchorFrame.maxY + 24).rounded(.up) - y)
            guard fits(frame) else { throw refuse("The cluster container must fit within a million points.") }
            element.set("x", frame.minX); element.set("y", frame.minY)
            element.set("w", frame.width); element.set("h", frame.height)
            return nil
        }
        let creating = fields["type"] != nil
        let measuredHeight = creating && element.type == "shape" && fields["h"] == nil
        for (key, defaultSize) in [("w", element.type == "container" ? 420.0 : 220.0),
                             ("h", element.type == "container" ? 280.0 : 88.0)] {
            if element.type == "text", key == "h" || element.fields[key] == nil { continue }
            let writing = creating || fields[key] != nil
            guard let stored = element.number(key) ?? (creating ? defaultSize : nil) else {
                throw refuse("\(key) needs a positive size of at most a million points.")
            }
            let size = writing ? stored.rounded() : stored
            guard size.isFinite, size > 0, size <= 1_000_000 else {
                throw refuse("\(key) needs a positive size of at most a million points.")
            }
            if writing { element.set(key, size) }
        }
        element.set("x", 0)
        element.set("y", 0)
        guard var rect = geometry.tableBounds(element), fits(rect) else {
            throw refuse("The placed element needs a readable frame within a million points.")
        }
        if measuredHeight {
            rect.size.height = rect.height.rounded(.up)
            element.set("h", rect.height)
        }
        var blockers: [CGRect] = []
        var unmeasured: [CGRect] = []
        for other in others {
            if relation == .inside, other.id == anchor.id { continue }
            guard let occupied = geometry.tableBounds(other) else {
                if other.number("x") == nil || other.number("y") == nil || (other.type == "stroke" && other.numbers.count < 2) { continue }
                throw refuse("Element \(other.id) has no readable frame.")
            }
            if relation == .inside, other.type == "container", occupied != anchorFrame, occupied.contains(anchorFrame) { continue }
            blockers.append(occupied)
            if items == nil, other.type == "shape", other.string("item") != nil { unmeasured.append(occupied) }
        }
        let limit: CGFloat = 1_000_000
        let position: CGPoint
        var grown: BoardDocument.Element?
        if let found = geometry.anchorLanding(relation, frame: anchorFrame, size: rect.size, gap: gap, blockers: blockers, limit: limit) {
            position = found
        } else if relation == .inside {
            guard by == "agent", anchor.string("by") == "agent", (anchor.string("changedBy") ?? "agent") == "agent" else {
                if geometry.anchorLanding(relation, frame: anchorFrame, size: rect.size, gap: gap,
                    blockers: blockers, limit: .greatestFiniteMagnitude) != nil {
                    throw refuse("No free position fits within a million points.")
                }
                throw refuse("No free position fits inside \(anchor.id).", code: "container_full")
            }
            guard anchor.number("x") == Double(anchorFrame.minX), anchor.number("y") == Double(anchorFrame.minY) else {
                throw refuse("Container \(anchor.id) cannot grow without shifting its origin.")
            }
            guard let expansion = geometry.growingInside(anchorFrame, size: rect.size, blockers: blockers, limit: limit),
                  fits(CGRect(origin: anchorFrame.origin, size: expansion.size)) else {
                throw refuse("No expanded position fits within a million points.")
            }
            var container = anchor
            if expansion.size.width > anchorFrame.width { container.set("w", expansion.size.width) }
            if expansion.size.height > anchorFrame.height { container.set("h", expansion.size.height) }
            grown = container
            position = expansion.position
        } else { throw refuse("No free position fits within a million points.") }
        let placed = CGRect(origin: position, size: rect.size)
        guard fits(placed) else {
            throw refuse("The resolved rectangle must fit within a million points.")
        }
        guard !unmeasured.contains(where: { $0.minX < placed.maxX && $0.maxX > placed.minX && $0.minY < placed.maxY }) else {
            throw refuse("An unrelated linked card's live title could cover this position.", code: "card_frame_unavailable")
        }
        element.set("x", position.x)
        element.set("y", position.y)
        return grown
    }
}
