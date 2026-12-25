import SwiftUI
// Blueprint: | `FaceCanvasOutline.swift` | The visible paint of one canvas mark in its own units: its shape or line as it is drawn, filled only where the face fills it (a text's measured lines, a symbol's or picture's box), cut by the clips it stands under, and how far a point is from it |

struct FaceCanvasOutline: Sendable {
    typealias Item = PartFace.Canvas.Item

    struct Clip: Sendable {
        let shape: Path
        let place: CGAffineTransform
    }

    let path: Path
    let half: Double
    let filled: Bool
    let box: CGRect

    init?(_ path: Path, half: Double = 0, filled: Bool = true) {
        box = path.cgPath.boundingBoxOfPath
        guard !box.isNull, box.width.isFinite, box.height.isFinite else { return nil }
        self.path = path; self.half = half; self.filled = filled
    }

    init?(_ item: Item) {
        let edge = (item.line ?? 1) / 2, stroked = item.stroke != nil || item.fill == nil
        switch item.kind {
        case "rect", "ellipse":
            guard let x = item.x, let y = item.y, let w = item.w, let h = item.h else { return nil }
            let frame = CGRect(x: x, y: y, width: w, height: h)
            self.init(item.kind == "rect" ? Path(roundedRect: frame, cornerRadius: item.r ?? 0, style: .continuous) : Path(ellipseIn: frame),
                      half: stroked ? edge : 0, filled: item.fill != nil)
        case "line":
            guard let x1 = item.x1, let y1 = item.y1, let x2 = item.x2, let y2 = item.y2 else { return nil }
            self.init(Path { path in
                path.move(to: CGPoint(x: x1, y: y1))
                path.addLine(to: CGPoint(x: x2, y: y2))
            }, half: edge, filled: false)
        case "path":
            guard let drawn = FaceCanvasPainter.path(item, 1) else { return nil }
            self.init(drawn, half: stroked ? edge : 0, filled: item.fill != nil)
        case "arc":
            guard let cx = item.cx, let cy = item.cy, let r = item.r, let from = item.from, let to = item.to else { return nil }
            self.init(FaceCanvasPainter.arc(cx, cy, r, from, to, 1), half: edge, filled: false)
        case "image":
            guard let x = item.x, let y = item.y, let w = item.w, let h = item.h else { return nil }
            self.init(Path(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: item.r ?? 0, style: .continuous))
        case "text":
            self.init(Self.path(FaceCanvasText.lines(item).map(\.frame)))
        case "symbol":
            guard let x = item.x, let y = item.y, let size = item.size else { return nil }
            self.init(Path(CGRect(x: x - size / 2, y: y - size / 2, width: size, height: size)))
        default:
            return nil
        }
    }

    static func path(_ frames: [CGRect]) -> Path { Path { path in frames.forEach { path.addRect($0) } } }

    var reached: CGRect { box.insetBy(dx: -half, dy: -half) }

    var paint: Path {
        let edge = half > 0 ? path.strokedPath(StrokeStyle(lineWidth: half * 2)) : nil
        guard filled else { return edge ?? Path() }
        return edge.map { path.union($0) } ?? path
    }

    func cut(by clips: [Clip], at place: CGAffineTransform) -> Self? {
        var seen = self
        for clip in clips {
            let shape = clip.shape.applying(clip.place.concatenating(place.inverted())), edge = seen.reached
            let corners = [CGPoint(x: edge.minX, y: edge.minY), CGPoint(x: edge.maxX, y: edge.minY),
                           CGPoint(x: edge.minX, y: edge.maxY), CGPoint(x: edge.maxX, y: edge.maxY)]
            if corners.allSatisfy({ shape.contains($0) }) { continue }
            guard let cut = Self(seen.paint.intersection(shape)) else { return nil }
            seen = cut
        }
        return seen
    }

    private static func mixed(_ parts: [(CGFloat, CGPoint)]) -> CGPoint {
        parts.reduce(into: CGPoint.zero) { sum, part in
            sum.x += part.0 * part.1.x
            sum.y += part.0 * part.1.y
        }
    }

    func away(_ point: CGPoint) -> Double {
        if filled, path.contains(point) { return 0 }
        var best = Double.infinity
        func segment(_ a: CGPoint, _ b: CGPoint) {
            let across = b.x - a.x, down = b.y - a.y
            let length = across * across + down * down
            let along = (point.x - a.x) * across + (point.y - a.y) * down
            let t: CGFloat = length > 0 ? min(1, max(0, along / length)) : 0
            let near = CGPoint(x: a.x + across * t, y: a.y + down * t)
            best = min(best, Double(hypot(point.x - near.x, point.y - near.y)))
        }
        var start = CGPoint.zero, last = CGPoint.zero
        func sampled(_ to: CGPoint, _ steps: Int, _ at: (CGFloat) -> CGPoint) {
            var from = last
            for step in 1...steps {
                let next = step == steps ? to : at(CGFloat(step) / CGFloat(steps))
                segment(from, next)
                from = next
            }
            last = to
        }
        path.forEach { element in
            switch element {
            case .move(let to):
                start = to
                last = to
            case .line(let to):
                segment(last, to)
                last = to
            case .quadCurve(let to, let control):
                let from = last
                sampled(to, 8) { t in
                    let u = 1 - t
                    let a = u * u, b = 2 * u * t, c = t * t
                    return Self.mixed([(a, from), (b, control), (c, to)])
                }
            case .curve(let to, let one, let two):
                let from = last
                sampled(to, 12) { t in
                    let u = 1 - t
                    let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
                    return Self.mixed([(a, from), (b, one), (c, two), (d, to)])
                }
            case .closeSubpath:
                segment(last, start)
                last = start
            }
        }
        return max(0, best - half)
    }
}
