import CoreGraphics
import Foundation
import NativeAgentShared
// Blueprint: | `KGMapMotion.swift` | What moves by itself on the knowledge map: the camera gliding to a place (`KGMapGlide`) and the near ones of a dragged thing following it on the house spring, each by how much else holds it, through a change of the graph (`KGMapFollow`) |

extension KGMapCamera {
    static let least: CGFloat = 0.08
    static let most: CGFloat = 5
}

struct KGMapGlide {
    let start: KGMapCamera
    let end: KGMapCamera
    private var gone = 0.0

    init(from start: KGMapCamera, to end: KGMapCamera) { self.start = start; self.end = end }

    mutating func step(_ dt: CFTimeInterval) -> KGMapCamera? {
        gone += dt / NativeAgentMotion.springDuration
        guard gone < 1 else { return nil }
        let part = CGFloat(gone * gone * (3 - 2 * gone))
        return KGMapCamera(middle: CGPoint(x: start.middle.x + (end.middle.x - start.middle.x) * part,
                                           y: start.middle.y + (end.middle.y - start.middle.y) * part),
                           zoom: start.zoom * pow(end.zoom / start.zoom, part))
    }
}

struct KGMapFollow {
    private struct Near {
        let home: CGPoint
        let share: CGFloat
        var spot: CGPoint
        var speed = CGPoint.zero
    }

    private(set) var led: Int
    private let start: CGPoint
    private var spot: CGPoint
    private var near: [Int: Near]
    private let still: Bool
    var things: [Int] { [led] + near.keys }
    private(set) var rests = true

    init(_ led: Int, in map: KGMap, spots: [CGPoint], shown: [Bool], still: Bool) {
        self.led = led
        start = spots[led]
        spot = start
        self.still = still
        near = Dictionary(map.near[led].filter { shown[$0] && map.near[$0].count <= 12 }.map {
            ($0, Near(home: spots[$0], share: 1 / CGFloat(max(1, map.near[$0].count)), spot: spots[$0]))
        }, uniquingKeysWith: { first, _ in first })
    }

    func carried(from map: KGMap, to next: KGMap) -> KGMapFollow? {
        guard let led = next.index[map.things[led].id] else { return nil }
        var carried = self
        carried.led = led
        carried.near = Dictionary(near.compactMap { at, one in next.index[map.things[at].id].map { ($0, one) } }, uniquingKeysWith: { first, _ in first })
        return carried
    }

    mutating func lead(to next: CGPoint) {
        spot = next
        rests = false
    }

    private func target(_ one: Near) -> CGPoint {
        CGPoint(x: one.home.x + (spot.x - start.x) * one.share, y: one.home.y + (spot.y - start.y) * one.share)
    }

    mutating func step(_ dt: CFTimeInterval) -> [(Int, CGPoint)] {
        guard !rests else { return [] }
        let turn = 2 * CGFloat.pi / CGFloat(NativeAgentMotion.springDuration)
        let pull = turn * turn, drag = 2 * CGFloat(NativeAgentMotion.springDamping) * turn
        let pieces = 4, part = CGFloat(dt) / CGFloat(pieces)
        var moves: [(Int, CGPoint)] = []
        rests = true
        for (thing, was) in near {
            var one = was
            let goal = target(one)
            if still { one.spot = goal; one.speed = .zero } else {
                for _ in 0..<pieces {
                    one.speed.x += ((goal.x - one.spot.x) * pull - one.speed.x * drag) * part
                    one.speed.y += ((goal.y - one.spot.y) * pull - one.speed.y * drag) * part
                    one.spot.x += one.speed.x * part
                    one.spot.y += one.speed.y * part
                }
                if hypot(goal.x - one.spot.x, goal.y - one.spot.y) < 0.2, hypot(one.speed.x, one.speed.y) < 2 {
                    one.spot = goal
                    one.speed = .zero
                } else { rests = false }
            }
            near[thing] = one
            moves.append((thing, one.spot))
        }
        return moves
    }
}
