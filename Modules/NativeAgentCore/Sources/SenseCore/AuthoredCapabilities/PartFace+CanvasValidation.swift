import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `PartFace+CanvasValidation.swift` | Canvas block validation: its space and stretch line, and each item's kind, fields, numbers, colours, words and a path's points (a line, quadratic or cubic per point; an image's src and fit among them), groups nested within, its asking and image items counted, every fault collected by index path and field, an item that is no object or of no kind skipped alone |

extension PartFace {
    static func validateFaceCanvas(_ block: [String: JSONValue], at path: Path, teach: String, _ faults: Faults) {
        func refused(_ place: Path, _ words: String) { faults.add(place, words, teach: teach) }
        func stray(_ fields: [String: JSONValue], _ allowed: [String], _ place: Path, _ what: String) {
            for unknown in Set(fields.keys).subtracting(allowed).sorted() {
                refused(place[unknown], "is not a field of " + what + ", which holds only: " + allowed.sorted().joined(separator: ", ") + ".")
            }
        }
        stray(block, ["kind", "key", "about", "canvas"], path, "a canvas block")
        guard case .object(let canvas)? = block["canvas"] else { return refused(path["canvas"], "canvas is {width, height, items:[…]}.") }
        let at = path["canvas"]
        stray(canvas, ["width", "height", "items", "stretch"], at, "canvas")
        for side in ["width", "height"] where canvasNumber(canvas[side]).map({ Canvas.sides.contains($0) }) != true {
            refused(at[side], "canvas.\(side) is a number from 1 to 4000: the logical space items are placed in.")
        }
        if let given = canvas["stretch"] {
            let fits = if let line = canvasNumber(given), let width = canvasNumber(canvas["width"]) { line > 0 && line < width } else { false }
            if !fits {
                refused(at["stretch"], "canvas.stretch is an x above 0 and below its width: where it widens when it has more room, what lies "
                    + "at or right of it moving with the trailing edge.")
            }
        }
        guard case .array(let items)? = canvas["items"], items.count <= Canvas.itemLimit else {
            return refused(at["items"], "canvas.items is a list of at most \(Canvas.itemLimit) items, drawn in order.")
        }
        var tally = CanvasTally()
        validateCanvasItems(items, at: at["items"], depth: 1, tally: &tally, faults, refused: refused, stray: stray)
        var over: [String] = []
        if tally.leaves > Canvas.itemLimit { over.append("canvas holds at most \(Canvas.itemLimit) items, counting each group's items; it holds \(tally.leaves).") }
        if tally.moving > Canvas.movingLimit { over.append("at most \(Canvas.movingLimit) items of a canvas carry a motion; it has \(tally.moving).") }
        if tally.asks > Ask.canvasLimit { over.append("at most \(Ask.canvasLimit) items of a canvas ask; it has \(tally.asks).") }
        if tally.images > Viewport.imageLimit { over.append("at most \(Viewport.imageLimit) items of a canvas are images; it has \(tally.images).") }
        if !over.isEmpty { refused(at["items"], over.joined(separator: " ")) }
    }

    private static func validateCanvasItems(_ items: [JSONValue], at path: Path, depth: Int, tally: inout CanvasTally, _ faults: Faults,
                                            refused: (Path, String) -> Void,
                                            stray: ([String: JSONValue], [String], Path, String) -> Void) {
        for (index, value) in items.enumerated() {
            let at = path[index]
            guard case .object(let item) = value else {
                refused(at, "is an object {kind, …}.")
                continue
            }
            guard let kind = item["kind"]?.stringValue, let shape = Canvas.fields[kind] else {
                refused(at["kind"], "is " + Canvas.kinds.joined(separator: ", ") + ".")
                continue
            }
            stray(item, Canvas.allowed(kind), at, "a \(kind)")
            for field in shape.needs where item[field] == nil {
                refused(at[field], "is missing: a \(kind) needs " + shape.needs.joined(separator: ", ") + ".")
            }
            for field in item.keys.sorted() where !["kind", "items", "ask", "about", "handle"].contains(field) {
                if let problem = canvasProblem(field, item[field] ?? .null, kind: kind) {
                    refused(at[field], problem.hasPrefix(".") ? field + problem : problem)
                }
            }
            walkAbout(item["about"], at: at["about"], faults)
            walkHandle(item["handle"], at: at["handle"], faults)
            if item["handle"] != nil, item["ask"] != nil {
                refused(at["ask"], "is on a mark that has a handle: a mark in the user's hand never asks. Put the ask on another mark, or take the handle off.")
            }
            if let from = canvasNumber(item["from"]), let to = canvasNumber(item["to"]), abs(to - from) > 360 {
                refused(at["to"], "from and to lie at most 360 degrees apart.")
            }
            for problem in canvasCraftProblems(item, kind: kind, tally: &tally) {
                let field = String(problem.dropFirst().prefix { $0.isLetter })
                refused(problem.hasPrefix(".") ? at[field] : at, problem.hasPrefix(".") ? String(problem.dropFirst()) : problem)
            }
            for (key, problem) in item["ask"].map({ askProblems($0, needsLabel: false) }) ?? [] {
                refused(key.map { at["ask"][$0] } ?? at["ask"], problem)
            }
            if let problem = canvasAskProblem(item, tally: &tally) {
                refused(at["ask"], problem.trimmingCharacters(in: .whitespaces))
            }
            if kind == "group" {
                guard depth < Canvas.depthLimit else {
                    refused(at, "(group) nests at most \(Canvas.depthLimit) deep.")
                    continue
                }
                guard case .array(let children)? = item["items"], !children.isEmpty, children.count <= Canvas.itemLimit else {
                    refused(at["items"], "is a list of 1 to \(Canvas.itemLimit) items, drawn in order in the group's space.")
                    continue
                }
                validateCanvasItems(children, at: at["items"], depth: depth + 1, tally: &tally, faults, refused: refused, stray: stray)
            } else {
                tally.leaves += 1
                if kind == "image" { tally.images += 1 }
            }
        }
    }

    static func canvasNumber(_ value: JSONValue?) -> Double? {
        switch value {
        case .int(let number)?: Double(number)
        case .double(let number)? where number.isFinite: number
        default: nil
        }
    }

    private static func canvasProblem(_ field: String, _ value: JSONValue, kind: String) -> String? {
        func words(_ limit: Int) -> String? {
            guard let text = value.stringValue, !text.isEmpty, text.count <= limit, !text.contains(where: \.isNewline) else {
                return "is one nonempty line of at most \(limit) characters."
            }
            return nil
        }
        let number = canvasNumber(value)
        switch field {
        case "x", "y", "x1", "y1", "x2", "y2", "cx", "cy", "from", "to":
            return number == nil ? "is a finite number." : nil
        case "w", "h", "r":
            return number.map { $0 >= 0 } == true ? nil : "is a finite number, 0 or more."
        case "line":
            return number.map { $0 > 0 && $0 <= Canvas.lineLimit } == true ? nil : "is a stroke width above 0 and at most 1000."
        case "opacity":
            return number.map { (0...1).contains($0) } == true ? nil : "is a number from 0 to 1."
        case "size":
            let sizes = kind == "text" ? Canvas.textSizes : Canvas.symbolSizes
            return number.map { sizes.contains($0) } == true ? nil
                : "is a number from \(Int(sizes.lowerBound)) to \(Int(sizes.upperBound))."
        case "closed", "round", "smooth":
            return value.boolValue == nil ? "is a Boolean." : nil
        case "fill", "stroke", "color":
            return canvasPaintProblem(value)
        case "weight":
            return Canvas.weights.contains(value.stringValue ?? "") ? nil : "is " + Canvas.weights.joined(separator: ", ") + "."
        case "anchor":
            return Canvas.anchors.contains(value.stringValue ?? "") ? nil : "is " + Canvas.anchors.joined(separator: ", ") + "."
        case "text":
            guard let text = value.stringValue, !text.isEmpty, text.count <= Canvas.textLimit else {
                return "is nonempty words of at most \(Canvas.textLimit) characters, breaking a line only in a text with lines above 1."
            }
            return nil
        case "label":
            return words(Canvas.labelLimit)
        case "name":
            guard let name = value.stringValue, !name.isEmpty, name.count <= Canvas.nameLimit, !name.contains(where: \.isWhitespace) else {
                return "is an SF Symbol name, such as gauge.with.needle."
            }
            return nil
        case "src":
            guard let src = value.stringValue else { return "is one string: a file path, an http(s) address or piece:<ref>." }
            if case .failure(let refusal) = Viewport.origin(src) { return "is no source I can draw: " + refusal.words }
            return nil
        case "fit" where kind == "image":
            return Viewport.fits.contains(value.stringValue ?? "") ? nil : "is " + Viewport.fits.joined(separator: " or ") + "."
        case "points":
            guard let points = value.arrayValue, Canvas.pointLimit.contains(points.count) else {
                return "is a list of \(Canvas.pointLimit.lowerBound) to \(Canvas.pointLimit.upperBound) points, the first [x, y]."
            }
            for (index, point) in points.enumerated() {
                let counts = index == 0 ? [2] : [2, 4, 6]
                guard let numbers = point.arrayValue, counts.contains(numbers.count), numbers.allSatisfy({ canvasNumber($0) != nil }) else {
                    return index == 0 ? "[0] is the [x, y] the path starts at, finite numbers."
                        : "[\(index)] is [x, y] a line to there, [cx, cy, x, y] a quadratic curve bent toward cx, cy, or "
                            + "[c1x, c1y, c2x, c2y, x, y] a cubic curve, finite numbers."
                }
            }
            return nil
        default:
            return canvasCraftFieldProblem(field, value)
        }
    }
}
