import Foundation
// Blueprint: | `FaceCanvasScene.swift` | One version of a canvas as the one list of marks everything reads: each node has its own identity (its id, or its path of positions and kinds) and was matched once to the mark it was, so it rests, glides from that, enters or leaves; at a moment it gives the marks as they are then (scalars sprung from old to new, a changed number rolled, other paint and text cross-faded, a mark whose control is in the user's hand standing where the hand put it); and it splits once into runs in drawing order, still, gliding or moving (what only glides stands apart from what moves on, so it is still again when it has arrived; a plain group whose own place did not change is split at its children, so only what changed is drawn again; one that blends goes with everything under it when anything there is live; past eight runs the neighbours that cost the fewest still marks a redraw are joined) |

struct FaceCanvasScene: Sendable {
    typealias Item = PartFace.Canvas.Item

    static let response = 0.35
    static let settle = 0.6
    private static let mostRuns = 8

    enum Stage: Sendable { case rests, glides(Item), enters, leaves }

    struct Node: Sendable {
        let id: String
        let item: Item
        let stage: Stage
        let nodes: [Node]
        let controls: Set<String>
        let glides: Bool
        let count: Int

        init(id: String, item: Item, stage: Stage, nodes: [Node]) {
            self.id = id; self.item = item; self.stage = stage; self.nodes = nodes
            count = nodes.reduce(1) { $0 + $1.count }
            if case .rests = stage { glides = nodes.contains(where: \.glides) } else { glides = true }
            var controls: Set<String> = []
            if case .leaves = stage {} else {
                if let control = item.handle?.control { controls.insert(control) }
                for node in nodes {
                    controls.formUnion(node.controls)
                }
            }
            self.controls = controls
        }

        var splits: Bool {
            guard item.kind == "group", case .rests = stage else { return false }
            return (item.opacity ?? 1) == 1 && item.motion == nil && item.handle == nil && item.blend == nil && item.glow == nil
                && item.shadow == nil && item.blur == nil
        }

        func holding(_ nodes: [Node]) -> Node { Node(id: id, item: item, stage: stage, nodes: nodes) }
    }

    struct Mark: Sendable {
        let id: String
        var item: Item
        var was: Item?
        var swap = false
        var fade = 1.0
        var presence = 1.0
        var leaving = false
        var children: [Mark] = []
    }

    struct Standing: Equatable, Sendable {
        let control: String
        let value: Double
    }

    struct Run: Sendable {
        var glides: Bool
        var moves: Bool
        var nodes: [Node]

        mutating func join(_ next: Run) {
            glides = glides || next.glides
            moves = moves || next.moves
            nodes.append(contentsOf: next.nodes)
        }

        var live: Bool { glides || moves }
    }

    let version = UUID()
    let original: PartFace.Canvas
    let width: Double
    let height: Double
    let start: Date
    let nodes: [Node]
    let runs: [Run]
    let names: Set<String>
    let seen: [PartFace.Seen]
    let spoken: String
    let readable: Bool
    let stops: [Stop]
    let grips: [String: PartFace.Handle.Grip]
    let rest: [Placed]

    init(_ canvas: PartFace.Canvas, original: PartFace.Canvas, after last: [Item]? = nil, at start: Date = .distantPast) {
        self.original = original
        width = canvas.width
        height = canvas.height
        self.start = start
        var taken: Set<String> = []
        let nodes = Self.match(last, canvas.shown, under: "", &taken)
        self.nodes = nodes
        runs = Self.runs(nodes)
        let items = original.flat
        seen = items.compactMap(\.seen)
        let words = items.flatMap(\.words)
        spoken = words.isEmpty ? "Drawing" : PartFace.oneLine(words.joined(separator: ", "), limit: 400)
        names = items.reduce(into: Set<String>()) { names, item in
            if let name = item.about { names.insert(name) }
            for run in item.named ?? [] { names.insert(run.about) }
        }
        readable = !names.isEmpty || !words.isEmpty || items.contains { $0.ask?.label != nil }
        let marks = Self.marks(nodes, at: nil, nil)
        rest = Self.placed(marks, time: 0, still: true)
        stops = Self.stops(rest)
        grips = Self.grips(marks)
    }

    var glides: Bool { runs.contains(where: \.glides) }

    func progress(at now: Date) -> Double? {
        let elapsed = max(0, now.timeIntervalSince(start))
        guard elapsed < Self.settle else { return nil }
        let omega = 2 * Double.pi / Self.response
        return 1 - (1 + omega * elapsed) * exp(-omega * elapsed)
    }

    func marks(at now: Date, _ standing: Standing? = nil) -> [Mark] { Self.marks(nodes, at: progress(at: now), standing) }

    static func marks(_ nodes: [Node], at t: Double?, _ standing: Standing?) -> [Mark] { nodes.compactMap { mark($0, at: t, standing) } }

    private static func mark(_ node: Node, at t: Double?, _ standing: Standing?) -> Mark? {
        if let standing, node.item.handle?.control == standing.control {
            if case .leaves = node.stage { return nil }
            var item = node.item
            item.handle?.stands = standing.value
            return Mark(id: node.id, item: item, children: marks(node.nodes, at: nil, standing))
        }
        guard let t else {
            if case .leaves = node.stage { return nil }
            return Mark(id: node.id, item: node.item, children: marks(node.nodes, at: nil, standing))
        }
        var mark = switch node.stage {
        case .rests: Mark(id: node.id, item: node.item)
        case .glides(let old): glide(old, node, t)
        case .enters: Mark(id: node.id, item: node.item, presence: t)
        case .leaves: Mark(id: node.id, item: node.item, presence: 1 - t, leaving: true)
        }
        mark.children = marks(node.nodes, at: t, standing)
        return mark
    }

    private static func match(_ old: [Item]?, _ new: [Item], under path: String, _ taken: inout Set<String>) -> [Node] {
        func key(_ item: Item, _ index: Int) -> String { item.id.map { "id:" + $0 } ?? "\(index):" + item.kind }
        var before: [String: Item] = [:]
        for (index, item) in (old ?? []).enumerated() { before[key(item, index)] = item }
        var kept: Set<String> = []
        var drawn: [Node] = []
        for (index, item) in new.enumerated() {
            let place = key(item, index)
            let id = item.id.flatMap { taken.insert($0).inserted ? $0 : nil } ?? path + "/" + place
            let within = path + "/" + place
            if old != nil, let prior = before[place], prior.kind == item.kind {
                kept.insert(place)
                drawn.append(Node(id: id, item: item, stage: same(prior, item) ? .rests : .glides(prior),
                                  nodes: match(prior.items ?? [], item.items ?? [], under: within, &taken)))
            } else {
                drawn.append(Node(id: id, item: item, stage: old == nil ? .rests : .enters, nodes: match(nil, item.items ?? [], under: within, &taken)))
            }
        }
        let leaving = (old ?? []).enumerated().filter { !kept.contains(key($0.element, $0.offset)) }.map { index, item in
            var none: Set<String> = []
            let id = path + "/gone " + key(item, index)
            return Node(id: id, item: item, stage: .leaves, nodes: match(nil, item.items ?? [], under: id, &none))
        }
        return leaving + drawn
    }

    private static func same(_ old: Item, _ new: Item) -> Bool {
        func drawn(_ item: Item) -> Item {
            var item = item
            item.items = nil; item.ask = nil; item.about = nil; item.named = nil; item.label = nil
            item.handle?.grip = nil
            return item
        }
        return drawn(old) == drawn(new)
    }

    private static func runs(_ nodes: [Node]) -> [Run] {
        var runs = joined(pieces(nodes))
        while runs.count > mostRuns {
            func weight(_ run: Run) -> Int { run.live ? 0 : run.nodes.reduce(0) { $0 + $1.count } }
            guard let seam = runs.indices.dropFirst().min(by: { weight(runs[$0 - 1]) + weight(runs[$0]) < weight(runs[$1 - 1]) + weight(runs[$1]) })
            else { break }
            let next = runs.remove(at: seam)
            runs[seam - 1].join(next)
        }
        return runs
    }

    private static func joined(_ pieces: [Run]) -> [Run] {
        pieces.reduce(into: []) { runs, piece in
            guard let i = runs.indices.last, runs[i].glides == piece.glides, runs[i].moves == piece.moves else { return runs.append(piece) }
            runs[i].join(piece)
        }
    }

    private static func pieces(_ nodes: [Node]) -> [Run] {
        let parts = nodes.map { node -> [Run] in
            guard node.glides || node.item.moves else { return [Run(glides: false, moves: false, nodes: [node])] }
            guard node.splits else { return [Run(glides: node.glides, moves: node.item.moves, nodes: [node])] }
            return joined(pieces(node.nodes)).map { Run(glides: $0.glides, moves: $0.moves, nodes: [node.holding($0.nodes)]) }
        }
        guard let last = nodes.lastIndex(where: { $0.item.blend != nil }) else { return parts.flatMap(\.self) }
        let under = parts[...last].flatMap(\.self)
        guard under.contains(where: \.live) else { return parts.flatMap(\.self) }
        return [Run(glides: under.contains(where: \.glides), moves: under.contains(where: \.moves), nodes: Array(nodes[...last]))]
            + parts[(last + 1)...].flatMap(\.self)
    }

    static func snapshot(_ marks: [Mark]) -> [Item] {
        marks.filter { !$0.leaving }.map { mark in
            var item = mark.item
            if item.items != nil { item.items = snapshot(mark.children) }
            if mark.presence < 1 { item.opacity = (item.opacity ?? 1) * mark.presence }
            return item
        }
    }

    private static func glide(_ old: Item, _ node: Node, _ t: Double) -> Mark {
        let new = node.item
        func mix(_ a: Double?, _ b: Double?) -> Double? {
            guard let a, let b else { return b }
            return a + (b - a) * t
        }
        var item = new
        item.x = mix(old.x, new.x); item.y = mix(old.y, new.y)
        item.w = mix(old.w, new.w); item.h = mix(old.h, new.h); item.r = mix(old.r, new.r)
        item.cx = mix(old.cx, new.cx); item.cy = mix(old.cy, new.cy)
        item.x1 = mix(old.x1, new.x1); item.y1 = mix(old.y1, new.y1)
        item.x2 = mix(old.x2, new.x2); item.y2 = mix(old.y2, new.y2)
        item.from = mix(old.from, new.from); item.to = mix(old.to, new.to)
        item.size = mix(old.size, new.size); item.line = mix(old.line, new.line)
        item.blur = mix(old.blur, new.blur); item.tracking = mix(old.tracking, new.tracking); item.width = mix(old.width, new.width)
        if old.scale != nil || new.scale != nil { item.scale = mix(old.scale ?? 1, new.scale ?? 1) }
        if old.rotate != nil || new.rotate != nil { item.rotate = mix(old.rotate ?? 0, new.rotate ?? 0) }
        item.opacity = mix(old.opacity ?? 1, new.opacity ?? 1)
        if let a = old.points, let b = new.points, a.count == b.count, zip(a, b).allSatisfy({ $0.count == $1.count }) {
            item.points = zip(a, b).map { pair in zip(pair.0, pair.1).map { $0 + ($1 - $0) * t } }
        }
        if let a = old.glow, let b = new.glow { item.glow?.radius = a.radius + (b.radius - a.radius) * t }
        if let a = old.shadow, let b = new.shadow {
            item.shadow?.radius = a.radius + (b.radius - a.radius) * t
            item.shadow?.x = mix(a.x ?? 0, b.x ?? 0)
            item.shadow?.y = mix(a.y ?? 0, b.y ?? 0)
        }
        if let from = old.handle, var handle = new.handle {
            handle.drawn = mix(from.drawn, handle.drawn)
            handle.stands = mix(from.stands, handle.stands)
            item.handle = handle
        }
        var mark = Mark(id: node.id, item: item, fade: t)
        var ghost = item
        ghost.fill = old.fill; ghost.stroke = old.stroke; ghost.color = old.color
        if old.fill != new.fill || old.stroke != new.stroke || old.color != new.color { mark.was = ghost }
        if new.kind == "text", let a = old.text, let b = new.text, a != b {
            if let rolled = rolled(a, b, t) {
                mark.item.text = rolled
                mark.was?.text = rolled
            } else {
                ghost.text = a
                mark.was = ghost
                mark.swap = true
            }
        }
        return mark
    }
}
