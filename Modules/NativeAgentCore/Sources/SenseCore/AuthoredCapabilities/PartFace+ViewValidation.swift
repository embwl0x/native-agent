import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `PartFace+ViewValidation.swift` | View block validation: its one src (or the read it binds src from), fit, aspect or height, radius, caption, alt and a movie's controls, loop, muted and poster, each fault collected at its path with what is wrong and then the view's whole shape; and the views a face holds, and the live pages and movies among them, counted against their limits at the first view past each |

extension PartFace {
    static func validateFaceView(_ block: [String: JSONValue], at path: Path, _ faults: Faults) {
        func refused(_ place: Path, _ words: String) { faults.add(place, words, teach: Viewport.shape) }
        for stray in Set(block.keys).subtracting(["kind", "key", "about", "view"]).sorted() {
            refused(path[stray], "a view block holds only kind, key and view.")
        }
        guard case .object(let view)? = block["view"] else { return refused(path["view"], "its view is an object holding its fields.") }
        let at = path["view"]
        for unknown in Set(view.keys).subtracting(Viewport.fields).sorted() {
            refused(at[unknown], "not a field of a view.")
        }
        func source(_ field: String) {
            guard let given = view[field] else { return }
            guard case .string(let src) = given else { return refused(at[field], "view.\(field) is one string.") }
            if case .failure(let refusal) = Viewport.origin(src) { refused(at[field], "view.\(field): " + refusal.words) }
        }
        source("src")
        source("poster")
        if let given = view["poster"]?.stringValue, case .success(let origin) = Viewport.origin(given) {
            let still: Bool
            switch origin {
            case .piece: still = true
            case .file(let path): still = Viewport.medium(of: path, remote: false) == "still"
            case .remote(let url): still = Viewport.medium(of: url.path, remote: true) == "still"
            }
            if !still { refused(at["poster"], "view.poster is a picture shown until the movie plays.") }
        }
        let bound = view["bind"] != nil
        if let bind = view["bind"] {
            if case .object(let entries) = bind, entries.keys.sorted() == ["src"], case .string(let src)? = entries["src"] {
                if case .failure(let refusal) = Binder.parse(src, list: false) { refused(at["bind"]["src"], "view.bind.src: " + refusal.words) }
            } else {
                refused(at["bind"], "view.bind is {src:'reads.<name>.value.<key>'}: the one field a view binds is its src.")
            }
        }
        if view["src"] == nil, !bound { refused(at["src"], "a view names its src or binds it.") }
        if view["src"] != nil, bound { refused(at["bind"], "a view names its src or binds it, not both.") }
        if let fit = view["fit"], !Viewport.fits.contains(fit.stringValue ?? "") {
            refused(at["fit"], "view.fit is " + Viewport.fits.joined(separator: " or ") + ".")
        }
        if view["aspect"] != nil, view["height"] != nil {
            refused(at["height"], "a view's frame comes from aspect or height, not both.")
        }
        func number(_ field: String, _ range: ClosedRange<Double>, _ words: String) {
            guard let given = view[field] else { return }
            if canvasNumber(given).map({ range.contains($0) }) != true { refused(at[field], "view.\(field) is " + words + ".") }
        }
        number("aspect", Viewport.aspects, "its width over its height, from 0.2 to 5")
        number("height", Viewport.heights, "its height in points, from 40 to 2000")
        number("r", Viewport.radii, "its corner radius, from 0 to 60")
        for field in ["caption", "alt"] {
            guard let given = view[field] else { continue }
            if given.stringValue.map({ !$0.isEmpty && $0.count <= Viewport.wordLimit && !$0.contains(where: \.isNewline) }) != true {
                refused(at[field], "view.\(field) is one nonempty line of at most \(Viewport.wordLimit) characters.")
            }
        }
        for field in ["controls", "loop", "muted"] where view[field] != nil && view[field]?.boolValue == nil {
            refused(at[field], "view.\(field) is a Boolean.")
        }
    }

    static func countFaceViews(_ sections: [JSONValue], _ faults: Faults) {
        let views = sections.enumerated().compactMap { (index, section) -> (index: Int, block: [String: JSONValue])? in
            guard let block = section.objectValue?["block"]?.objectValue, block["kind"] == .string("view") else { return nil }
            return (index, block)
        }
        if views.count > Viewport.faceLimit {
            faults.add(Path()["sections"][views[Viewport.faceLimit].index]["block"], "A face holds at most \(Viewport.faceLimit) views; this one "
                + "holds \(views.count). Show the rest on a canvas as images or in another pane.")
        }
        let live = views.filter { view in
            switch view.block["view"]?.objectValue?["src"]?.stringValue.map({ Viewport.origin($0) }) {
            case .success(.file(let path))?: Viewport.medium(of: path, remote: false) == "motion"
            case .success(.remote(let url))?: Viewport.medium(of: url.path, remote: true) != "still"
            default: false
            }
        }
        if live.count > Viewport.liveLimit {
            faults.add(Path()["sections"][live[Viewport.liveLimit].index]["block"]["view"]["src"], "A pane plays at most \(Viewport.liveLimit) live pages "
                + "and movies at once; this face holds \(live.count). Show the rest as pictures, or in another pane (all your panes play at most "
                + "\(Viewport.liveAcross)).")
        }
    }
}
