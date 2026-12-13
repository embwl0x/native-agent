import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `PartFace+CanvasCraftValidation.swift` | Canvas craft validation: paints and gradients, glow, shadow, blur, blend, dash, text design, width, fit, lines (and the line breaks they allow) and leading, a smooth path's points, group placement and clip (and its fade), motions, unique ids (never echoed) and the moving and asking tally, each cross-field problem of an item its own |

struct CanvasTally {
    var leaves = 0
    var moving = 0
    var asks = 0
    var images = 0
    var ids: Set<String> = []
}

extension PartFace {
    private static var colourWords: String { "a colour: " + Canvas.Paint.tokens.joined(separator: ", ") + ", #RRGGBB or #RRGGBBAA" }

    static func canvasCraftProblems(_ item: [String: JSONValue], kind: String, tally: inout CanvasTally) -> [String] {
        var problems: [String] = []
        if let id = item["id"]?.stringValue, !tally.ids.insert(id).inserted {
            problems.append(".id is another item's id too; an id is unique in its canvas.")
        }
        if kind == "text", item["fit"] != nil, item["width"] == nil { problems.append(".fit fits the text to its width: give it width too.") }
        if item["lines"] != nil, item["width"] == nil { problems.append(".lines wraps the text within its width: give it width too.") }
        if item["leading"] != nil, (canvasNumber(item["lines"]) ?? 1) < 2 { problems.append(".leading spaces a text's lines: give it lines above 1 too.") }
        if item["text"]?.stringValue?.contains(where: \.isNewline) == true, (canvasNumber(item["lines"]) ?? 1) < 2 {
            problems.append(".text breaks a line only in a text with lines above 1 and a width; give it lines, or keep it one line.")
        }
        if item["smooth"]?.boolValue == true, item["points"]?.arrayValue?.contains(where: { $0.arrayValue?.count != 2 }) == true {
            problems.append(".points of a smooth path are [x, y] each: the curve runs through them, so it takes no control points.")
        }
        guard case .object(let motion)? = item["motion"], let name = motion["kind"]?.stringValue else { return problems }
        tally.moving += 1
        if name == "march", item["dash"] == nil { problems.append(".motion march moves a dashed stroke: give the item dash.") }
        if name == "sweep", kind != "arc" { problems.append(".motion sweep travels along an arc; this item is a \(kind).") }
        return problems
    }

    static func canvasPaintProblem(_ value: JSONValue) -> String? {
        if let words = value.stringValue { return Canvas.Paint(words) == nil ? "is " + colourWords + ", or a gradient." : nil }
        let shape = "is " + colourWords + ", or a gradient {linear|radial|angular:[2 to 8 colours], stops?:[0…1 each], opacities?:[0…1 each], "
            + "from?:[x,y], to?:[x,y] (linear), at?:[x,y], r? (radial), at?:[x,y], from?:degrees (angular)}."
        guard let paint = value.objectValue else { return shape }
        let forms = Canvas.gradientFields.keys.filter { paint[$0] != nil }.sorted()
        guard forms.count == 1, let form = forms.first, let fields = Canvas.gradientFields[form] else { return shape }
        let allowed = [form, "stops", "opacities"] + fields
        let unknown = Set(paint.keys).subtracting(allowed).sorted()
        guard unknown.isEmpty else {
            return "holds a field a \(form) gradient does not take; it holds only " + allowed.joined(separator: ", ") + "."
        }
        guard let colours = paint[form]?.arrayValue, Canvas.stopLimit.contains(colours.count) else {
            return "." + form + " is a list of 2 to 8 colours."
        }
        for (index, colour) in colours.enumerated() where colour.stringValue.flatMap(Canvas.Paint.init) == nil {
            return "." + form + "[\(index)] is " + colourWords + "."
        }
        if let stops = paint["stops"] {
            let numbers = stops.arrayValue?.compactMap { canvasNumber($0) } ?? []
            guard numbers.count == colours.count, numbers.allSatisfy({ (0...1).contains($0) }), numbers == numbers.sorted() else {
                return ".stops is one number from 0 to 1 per colour, in rising order."
            }
        }
        if let opacities = paint["opacities"] {
            let numbers = opacities.arrayValue?.compactMap { canvasNumber($0) } ?? []
            guard numbers.count == colours.count, numbers.allSatisfy({ (0...1).contains($0) }) else {
                return ".opacities is one opacity from 0 to 1 per colour."
            }
        }
        for field in fields where paint[field] != nil {
            let value = paint[field] ?? .null
            if field == "r" {
                guard canvasNumber(value).map({ $0 >= 0 }) == true else { return ".r is a finite number, 0 or more." }
            } else if form == "angular", field == "from" {
                guard canvasNumber(value) != nil else { return ".from is the start angle in degrees, 0 at 12 o'clock." }
            } else if canvasPair(value) == nil {
                return "." + field + " is an [x, y] pair of finite numbers."
            }
        }
        return nil
    }

    static func canvasCraftFieldProblem(_ field: String, _ value: JSONValue) -> String? {
        let number = canvasNumber(value)
        func said(_ bound: Double) -> String { bound == bound.rounded() ? String(Int(bound)) : String(bound) }
        func within(_ range: ClosedRange<Double>) -> String? {
            number.map { range.contains($0) } == true ? nil : "is a number from \(said(range.lowerBound)) to \(said(range.upperBound))."
        }
        switch field {
        case "id":
            guard let id = value.stringValue, !id.isEmpty, id.count <= Canvas.idLimit, !id.contains(where: \.isNewline) else {
                return "is a short name of 1 to \(Canvas.idLimit) characters, unique in its canvas."
            }
            return nil
        case "blur": return within(Canvas.blurRadii)
        case "tracking": return within(Canvas.trackings)
        case "width": return within(Canvas.sides)
        case "fit": return Canvas.fits.contains(value.stringValue ?? "") ? nil : "is " + Canvas.fits.joined(separator: " or ") + "."
        case "scale": return within(Canvas.scales)
        case "rotate": return within(-360...360)
        case "mono": return value.boolValue == nil ? "is a Boolean." : nil
        case "lines":
            guard let count = number, count == count.rounded(), (1...Double(Canvas.lineCounts.upperBound)).contains(count) else {
                return "is a whole number from 1 to \(Canvas.lineCounts.upperBound): the most lines a text too wide for its width breaks into, "
                    + "the last cut if it still runs long; what lies below a top-level one moves down."
            }
            return nil
        case "leading": return within(Canvas.leadings)
        case "blend": return Canvas.blends.contains(value.stringValue ?? "") ? nil : "is " + Canvas.blends.joined(separator: ", ") + "."
        case "design": return Canvas.designs.contains(value.stringValue ?? "") ? nil : "is " + Canvas.designs.joined(separator: ", ") + "."
        case "dash":
            let lengths = value.arrayValue?.compactMap { canvasNumber($0) } ?? []
            guard Canvas.dashLimit.contains(lengths.count), lengths.count == value.arrayValue?.count,
                  lengths.allSatisfy({ (0...Canvas.lineLimit).contains($0) }), lengths.reduce(0, +) > 0 else {
                return "is a list of 1 to 8 lengths [on, off, …], each from 0 to 1000, not all 0."
            }
            return nil
        case "glow": return canvasEffectProblem(value, needs: ["radius"], may: ["color"])
        case "shadow": return canvasEffectProblem(value, needs: ["radius"], may: ["x", "y", "color"])
        case "clip": return canvasClipProblem(value)
        case "motion": return canvasMotionProblem(value)
        default: return nil
        }
    }

    private static func canvasPair(_ value: JSONValue) -> [Double]? {
        guard let pair = value.arrayValue, pair.count == 2 else { return nil }
        let numbers = pair.compactMap { canvasNumber($0) }
        return numbers.count == 2 ? numbers : nil
    }

    private static func canvasFields(_ fields: [String: JSONValue], needs: [String], may: [String], what: String) -> String? {
        let allowed = needs + may
        let unknown = Set(fields.keys).subtracting(allowed).sorted()
        guard unknown.isEmpty else { return "holds a field " + what + " does not take; it holds only " + allowed.joined(separator: ", ") + "." }
        let missing = needs.filter { fields[$0] == nil }
        return missing.isEmpty ? nil : "needs " + missing.joined(separator: ", ") + "."
    }

    private static func canvasEffectProblem(_ value: JSONValue, needs: [String], may: [String]) -> String? {
        guard let effect = value.objectValue else { return "is {" + (needs + may.map { $0 + "?" }).joined(separator: ", ") + "}." }
        if let problem = canvasFields(effect, needs: needs, may: may, what: "it") { return problem }
        guard let radius = canvasNumber(effect["radius"]), Canvas.glowRadii.contains(radius) else { return ".radius is a number from 0 to 60." }
        for side in ["x", "y"] where effect[side] != nil {
            guard let offset = canvasNumber(effect[side]), abs(offset) <= Canvas.offsetLimit else { return "." + side + " is a number from -200 to 200." }
        }
        if let colour = effect["color"], colour.stringValue.flatMap(Canvas.Paint.init) == nil { return ".color is " + colourWords + "." }
        return nil
    }

    private static func canvasClipProblem(_ value: JSONValue) -> String? {
        guard let clip = value.objectValue else { return "is {kind:rect|ellipse, x, y, w, h, r?, fade?:{from:[x,y], to:[x,y]}} in the group's space." }
        if let problem = canvasFields(clip, needs: ["kind", "x", "y", "w", "h"], may: ["r", "fade"], what: "a clip") { return problem }
        guard Canvas.clipKinds.contains(clip["kind"]?.stringValue ?? "") else { return ".kind is rect or ellipse." }
        for side in ["x", "y"] where canvasNumber(clip[side]) == nil { return "." + side + " is a finite number." }
        for side in ["w", "h", "r"] where clip[side] != nil && canvasNumber(clip[side]).map({ $0 >= 0 }) != true {
            return "." + side + " is a finite number, 0 or more."
        }
        if let fade = clip["fade"] {
            guard let ends = fade.objectValue, Set(ends.keys) == ["from", "to"], let from = ends["from"].flatMap({ canvasPair($0) }),
                  let to = ends["to"].flatMap({ canvasPair($0) }), from != to else {
                return ".fade is {from:[x,y], to:[x,y]}, two different points: the clip shows fully at from and nothing at to."
            }
        }
        return nil
    }

    private static func canvasMotionProblem(_ value: JSONValue) -> String? {
        let shape = "is {kind, …}: spin {period, about?:[x,y]}, pulse {period, low?}, march {speed}, sweep {period}, "
            + "drift {period, x?, y?, scale?, rotate?, opacity?, loop?}."
        guard let motion = value.objectValue, let kind = motion["kind"]?.stringValue, let fields = Canvas.motions[kind] else { return shape }
        if let problem = canvasFields(motion, needs: ["kind"] + fields.needs, may: fields.may, what: "a \(kind) motion") { return problem }
        if motion["period"] != nil, canvasNumber(motion["period"]).map({ Canvas.periods.contains($0) }) != true {
            return ".period is seconds per cycle, from 0.5 to 600."
        }
        if motion["low"] != nil, canvasNumber(motion["low"]).map({ (0...1).contains($0) }) != true { return ".low is an opacity from 0 to 1." }
        if motion["speed"] != nil, canvasNumber(motion["speed"]).map({ Canvas.speeds.contains($0) }) != true {
            return ".speed is units per second, from -400 to 400."
        }
        if let about = motion["about"], canvasPair(about) == nil { return ".about is an [x, y] pair of finite numbers." }
        guard kind == "drift" else { return nil }
        for side in ["x", "y"] where motion[side] != nil && canvasNumber(motion[side]).map({ Canvas.driftReach.contains($0) }) != true {
            return "." + side + " is how far it travels, in canvas units, from -4000 to 4000."
        }
        if motion["scale"] != nil, canvasNumber(motion["scale"]).map({ Canvas.scales.contains($0) }) != true {
            return ".scale is the size it grows or shrinks to about its centre, from 0.05 to 20."
        }
        if motion["rotate"] != nil, canvasNumber(motion["rotate"]).map({ (-360...360).contains($0) }) != true {
            return ".rotate is the degrees it turns to about its centre, from -360 to 360."
        }
        if motion["opacity"] != nil, canvasNumber(motion["opacity"]).map({ (0...1).contains($0) }) != true {
            return ".opacity is the opacity it fades to, from 0 to 1."
        }
        if motion["loop"] != nil, motion["loop"]?.boolValue == nil { return ".loop is a Boolean." }
        guard Canvas.driftRest.contains(where: { key, rest in canvasNumber(motion[key]).map { $0 != rest } == true }) else {
            return "drift travels somewhere: give it x, y or rotate other than 0, or scale or opacity other than 1, the state it moves to and back from."
        }
        return nil
    }
}
