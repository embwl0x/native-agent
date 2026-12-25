import SwiftUI
// Blueprint: | `FaceCanvasScene+Touch.swift` | What a canvas scene means under a hand: its marks read flat, back to front, each with its identity, its place, its visible paint (cut by every clip it stands under) and what it, or the group it stands in, asks, moves and is about, the innermost meaning winning and a mark that moves a control never asking, a text's named words as marks of their own in front of it; the mark at a point (the frontmost whose paint is there, else the nearest visible paint within the generous reach; one leaving, faded out or clipped away never); and the stops the keyboard and VoiceOver move by, one per asking mark, per control in a mark's hand and per name, from that same paint, worked out once per version where the marks come to rest |

extension FaceCanvasScene {
    struct Meaning: Sendable {
        struct Asking: Sendable { let id: String; let ask: PartFace.Ask; let label: String }
        struct Handling: Sendable { let id: String; let handle: PartFace.Handle; let within: CGAffineTransform }
        struct Naming: Sendable, Equatable { let id: String; let name: String }

        var ask: Asking?
        var handle: Handling?
        var about: Naming?

        var isEmpty: Bool { ask == nil && handle == nil && about == nil }

        func own(_ id: String) -> Bool { ask?.id == id || handle?.id == id || about?.id == id }
    }

    struct Placed: Sendable {
        let id: String
        let label: String?
        let place: CGAffineTransform
        let outline: FaceCanvasOutline?
        let meaning: Meaning
        var within = 0..<0
    }

    struct Stop: Identifiable, Sendable {
        let id: String
        let frame: CGRect
        var grasp: Path
        let ask: Meaning.Asking?
        let grip: PartFace.Handle.Grip?
        let about: String?
        let label: String?
    }

    var touched: Bool { !stops.isEmpty }

    func placed(at now: Date, _ standing: Standing?, still: Bool) -> [Placed] {
        if standing == nil, still || !runs.contains(where: \.moves), progress(at: now) == nil { return rest }
        return Self.placed(marks(at: now, standing), time: now.timeIntervalSinceReferenceDate, still: still)
    }

    static func placed(_ marks: [Mark], time: Double, still: Bool) -> [Placed] {
        var placed: [Placed] = []
        func walk(_ marks: [Mark], _ place: CGAffineTransform, _ clips: [FaceCanvasOutline.Clip], _ seen: Double, _ meaning: Meaning) {
            for mark in marks where !mark.leaving {
                let item = mark.item
                let moved = mark.moved(time: time, still: still)
                let shown = seen * mark.presence * (item.opacity ?? 1) * moved.fade
                let stands = moved.place.concatenating(place)
                guard shown > 0.05, hypot(stands.a, stands.b) > 0 else { continue }
                var meant = meaning
                if let handle = item.handle {
                    meant.ask = nil
                    meant.handle = handle.grip?.scale == nil ? nil : .init(id: mark.id, handle: handle, within: place)
                } else if let ask = item.ask {
                    meant.handle = nil
                    meant.ask = .init(id: mark.id, ask: ask, label: item.askLabel)
                }
                if let about = item.about { meant.about = .init(id: mark.id, name: about) }
                guard item.kind == "group" else {
                    let outline = meant.isEmpty ? nil : FaceCanvasOutline(item)?.cut(by: clips, at: stands)
                    placed.append(Placed(id: mark.id, label: item.label, place: stands, outline: outline, meaning: meant))
                    for (index, words) in FaceCanvasText.names(item).enumerated() {
                        let id = mark.id + "/words " + String(index)
                        meant.about = .init(id: id, name: words.name)
                        placed.append(Placed(id: id, label: nil, place: stands,
                                             outline: FaceCanvasOutline(FaceCanvasOutline.path(words.frames))?.cut(by: clips, at: stands), meaning: meant))
                    }
                    continue
                }
                let index = placed.count
                placed.append(Placed(id: mark.id, label: item.label, place: stands, outline: nil, meaning: meant))
                let inner = item.inside.concatenating(stands)
                walk(mark.children, inner, clips + (item.clip.map { [FaceCanvasOutline.Clip(shape: $0.path(1), place: inner)] } ?? []), shown, meant)
                placed[index].within = (index + 1)..<placed.count
            }
        }
        walk(marks, .identity, [], 1, Meaning())
        return placed
    }

    static func hit(_ point: CGPoint, in placed: [Placed], unit: Double) -> Placed? {
        let reach = PartFace.Ask.reach / 2
        var nearest: (mark: Placed, away: Double)?
        for mark in placed.reversed() {
            guard !mark.meaning.isEmpty, let outline = mark.outline else { continue }
            let own = unit / Double(hypot(mark.place.a, mark.place.b)), local = point.applying(mark.place.inverted())
            guard outline.reached.insetBy(dx: -reach * own, dy: -reach * own).contains(local) else { continue }
            let away = outline.away(local) / own
            if away == 0 { return mark }
            if away <= reach, away < nearest?.away ?? .infinity { nearest = (mark, away) }
        }
        return nearest?.mark
    }

    static func stops(_ placed: [Placed]) -> [Stop] {
        var stops: [Stop] = []
        var names: Set<String> = [], controls: [String: Int] = [:]
        for mark in placed where mark.meaning.own(mark.id) {
            let parts = mark.within.isEmpty ? [mark] : Array(placed[mark.within])
            let frames = parts.compactMap { part in part.outline.map { $0.reached.applying(part.place) } }
            guard let first = frames.first else { continue }
            let ask = mark.meaning.ask.flatMap { $0.id == mark.id ? $0 : nil }
            let grip = mark.meaning.handle.flatMap { $0.id == mark.id ? $0.handle.grip : nil }
            let about = mark.meaning.about?.name, named = mark.meaning.about?.id == mark.id
            var grasp = Path()
            if grip != nil {
                for part in parts where part.meaning.handle?.id == mark.id {
                    if let outline = part.outline { grasp.addPath(outline.paint, transform: part.place) }
                }
            }
            let held = grip.flatMap { controls[$0.row] }
            if let held { stops[held].grasp.addPath(grasp) }
            guard ask != nil || grip != nil && held == nil || named && about.map({ !names.contains($0) }) == true else { continue }
            if let grip, held == nil { controls[grip.row] = stops.count }
            if let about { names.insert(about) }
            stops.append(Stop(id: mark.id, frame: frames.dropFirst().reduce(first) { $0.union($1) }, grasp: held == nil ? grasp : Path(), ask: ask, grip: held == nil ? grip : nil,
                              about: about, label: mark.label))
        }
        return stops
    }

    static func grips(_ marks: [Mark]) -> [String: PartFace.Handle.Grip] {
        var grips: [String: PartFace.Handle.Grip] = [:]
        func walk(_ marks: [Mark]) {
            for mark in marks {
                if let grip = mark.item.handle?.grip { grips[grip.row] = grip }
                walk(mark.children)
            }
        }
        walk(marks)
        return grips
    }
}

extension FaceCanvasScene.Mark {
    func moved(time: Double, still: Bool) -> (place: CGAffineTransform, fade: Double) {
        let stirred = FaceCanvasPainter.stirred(item, time: time, still: still)
        guard let handle = item.handle else { return stirred }
        return (stirred.place.concatenating(handle.shift), stirred.fade)
    }
}

extension PartFace.Canvas.Item {
    var inside: CGAffineTransform {
        CGAffineTransform(translationX: x ?? 0, y: y ?? 0).rotated(by: (rotate ?? 0) * Double.pi / 180).scaledBy(x: scale ?? 1, y: scale ?? 1)
    }
}

extension PartFace.Canvas.Clip {
    func path(_ k: Double) -> Path {
        let frame = CGRect(x: x * k, y: y * k, width: w * k, height: h * k)
        return kind == "ellipse" ? Path(ellipseIn: frame) : Path(roundedRect: frame, cornerRadius: (r ?? 0) * k, style: .continuous)
    }
}
