import AppKit
import NativeAgentShared
// Blueprint: | `KGMap.swift` | What the knowledge map draws, made off the main actor: each thing once with its size and name, the pairs that touch, who is near whom and which names matter most; its saved spot, or one found beside what it touches while everything already placed holds still (`KGMapPlacing`) |

struct KGMap: Sendable {
    struct Thing: Sendable, Equatable {
        let id: String
        let name: String
        let short: String
        let kind: String
        let radius: CGFloat
        let width: CGFloat
    }

    struct Link: Sendable, Hashable { let from: Int; let to: Int }

    struct Source: Equatable, Sendable {
        let entities: [FaceGraphEntity]
        let edges: [FaceGraphEdge]
    }

    let things: [Thing]
    let links: [Link]
    let near: [[Int]]
    let linksOf: [[Int]]
    let ranked: [Int]
    let spots: [CGPoint]
    let index: [String: Int]

    static let nameHeight: CGFloat = 14
    static func font() -> NSFont { .systemFont(ofSize: ShellType.captionSize) }

    static func width(_ name: String) -> CGFloat {
        (name as NSString).size(withAttributes: [.font: font()]).width.rounded(.up) + 6
    }

    @concurrent static func laidOut(_ source: Source, known: [String: CGPoint]) async -> KGMap? {
        var index: [String: Int] = [:]
        let entities = source.entities.filter { hasUsableID($0) }.sorted { $0.id < $1.id }
            .filter { entity in
                guard index[entity.id] == nil else { return false }
                index[entity.id] = index.count
                return true
            }
        var seen: Set<Link> = []
        var links: [Link] = [], near = Array(repeating: [Int](), count: entities.count), linksOf = near
        for edge in source.edges {
            guard let from = index[edge.from], let to = index[edge.to], from != to,
                  seen.insert(Link(from: min(from, to), to: max(from, to))).inserted else { continue }
            near[from].append(to)
            near[to].append(from)
            linksOf[from].append(links.count)
            linksOf[to].append(links.count)
            links.append(Link(from: from, to: to))
        }
        let ranked = KGMapPlacing.ranked(near.indices, by: near)
        guard let spots = KGMapPlacing.spots(near: near, ranked: ranked, known: entities.map { known[$0.id] }) else { return nil }
        let things = entities.indices.map { at in
            let entity = entities[at]
            let name = entity.name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let short = compactLabel(name)
            return Thing(id: entity.id, name: name, short: short,
                         kind: entity.kind, radius: min(20, 5 + 2 * CGFloat(near[at].count).squareRoot()), width: width(short))
        }
        return KGMap(things: things, links: links, near: near, linksOf: linksOf, ranked: ranked, spots: spots, index: index)
    }

    static func hasUsableID(_ entity: FaceGraphEntity) -> Bool {
        !entity.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func kinds(_ entities: [FaceGraphEntity]) -> [String] {
        let present = Set(entities.map(\.kind))
        let known = KnowledgeGraphFilterCatalog.selectableKinds.filter(present.contains)
        return known + present.subtracting(known).sorted()
    }

    private static func compactLabel(_ normalized: String) -> String {
        guard normalized.count > 24 else { return normalized }
        let cut = normalized.prefix(24)
        let words = TextBoundary.words(cut)
        return String(words.count >= 8 ? words : cut) + "…"
    }
}

enum KGMapPlacing {
    static let room: CGFloat = 62
    private static let reach = room * 4
    private static let steps = 220

    private struct Cell: Hashable { let x: Int; let y: Int }

    private struct Grid {
        let size: CGFloat
        var cells: [Cell: [Int]] = [:]

        func cell(_ spot: CGPoint) -> Cell { Cell(x: Int((spot.x / size).rounded(.down)), y: Int((spot.y / size).rounded(.down))) }
        mutating func add(_ thing: Int, at spot: CGPoint) { cells[cell(spot), default: []].append(thing) }
        func around(_ spot: CGPoint, _ visit: (Int) -> Void) {
            let middle = cell(spot)
            for x in middle.x - 1...middle.x + 1 {
                for y in middle.y - 1...middle.y + 1 { cells[Cell(x: x, y: y)]?.forEach(visit) }
            }
        }
    }

    static func ranked(_ things: some Sequence<Int>, by near: [[Int]]) -> [Int] {
        things.sorted { near[$0].count == near[$1].count ? $0 < $1 : near[$0].count > near[$1].count }
    }

    static func spots(near: [[Int]], ranked: [Int], known: [CGPoint?]) -> [CGPoint]? {
        var spots = known
        let fresh = spots.indices.filter { spots[$0] == nil }
        guard !fresh.isEmpty else { return spots.compactMap { $0 } }
        let placed = spots.compactMap { $0 }
        let middle = placed.isEmpty ? .zero : CGPoint(x: placed.reduce(0) { $0 + $1.x } / CGFloat(placed.count),
                                                      y: placed.reduce(0) { $0 + $1.y } / CGFloat(placed.count))
        let order = placed.isEmpty ? ranked : ranked.filter { known[$0] == nil }
        guard seat(&spots, near: near, order: order, middle: middle) else { return nil }
        var all = spots.compactMap { $0 }
        guard relax(&all, near: near, moving: fresh, middle: middle) else { return nil }
        return all
    }

    private static func seat(_ spots: inout [CGPoint?], near: [[Int]], order: [Int], middle: CGPoint) -> Bool {
        var grid = Grid(size: room)
        for (thing, spot) in spots.enumerated() { if let spot { grid.add(thing, at: spot) } }
        var queue = order.filter { near[$0].contains { spots[$0] != nil } }
        var queued = Set(queue)
        var at = 0, next = 0, rim = 0
        while true {
            guard !Task.isCancelled else { return false }
            let thing: Int
            if at < queue.count { thing = queue[at]; at += 1 }
            else if next < order.count { thing = order[next]; next += 1 }
            else { return true }
            guard spots[thing] == nil else { continue }
            let beside = near[thing].compactMap { spots[$0] }
            let start = beside.isEmpty ? middle : CGPoint(x: beside.reduce(0) { $0 + $1.x } / CGFloat(beside.count),
                                                          y: beside.reduce(0) { $0 + $1.y } / CGFloat(beside.count))
            var step = beside.isEmpty ? rim : 1
            var spot = start
            while true {
                let turn = CGFloat(step) * 2.399963, out = room * 0.8 * CGFloat(step).squareRoot()
                spot = CGPoint(x: start.x + cos(turn) * out, y: start.y + sin(turn) * out)
                var taken = false
                grid.around(spot) { other in
                    if let there = spots[other], hypot(there.x - spot.x, there.y - spot.y) < room * 0.7 { taken = true }
                }
                step += 1
                if !taken { break }
            }
            if beside.isEmpty { rim = step }
            spots[thing] = spot
            grid.add(thing, at: spot)
            queue += ranked(near[thing].filter { spots[$0] == nil && queued.insert($0).inserted }, by: near)
        }
    }

    private static func relax(_ spots: inout [CGPoint], near: [[Int]], moving: [Int], middle: CGPoint) -> Bool {
        for step in 0..<steps {
            guard !Task.isCancelled else { return false }
            let most = room * 1.6 * (1 - CGFloat(step) / CGFloat(steps)) + 0.5
            var grid = Grid(size: reach)
            for (thing, spot) in spots.enumerated() { grid.add(thing, at: spot) }
            var moves: [CGPoint] = []
            moves.reserveCapacity(moving.count)
            for thing in moving {
                let spot = spots[thing]
                var push = CGPoint(x: (middle.x - spot.x) * 0.012, y: (middle.y - spot.y) * 0.012)
                grid.around(spot) { other in
                    guard other != thing else { return }
                    var x = spot.x - spots[other].x, y = spot.y - spots[other].y
                    if x == 0, y == 0 { x = thing < other ? 0.1 : -0.1; y = 0.07 }
                    let far = max(0.1, hypot(x, y))
                    guard far < reach else { return }
                    let force = room * room / far * (1 - far / reach)
                    push.x += x / far * force
                    push.y += y / far * force
                }
                for other in near[thing] {
                    let x = spots[other].x - spot.x, y = spots[other].y - spot.y
                    let far = hypot(x, y), held = CGFloat(min(near[thing].count, near[other].count)).squareRoot()
                    push.x += x * far / room / held
                    push.y += y * far / room / held
                }
                let force = hypot(push.x, push.y), limit = force > most ? most / force : 1
                moves.append(CGPoint(x: push.x * limit, y: push.y * limit))
            }
            for (thing, move) in zip(moving, moves) { spots[thing].x += move.x; spots[thing].y += move.y }
        }
        return true
    }
}
