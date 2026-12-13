import SwiftUI
// Blueprint: | `FaceCanvasAsks.swift` | A canvas's asking items as tap targets over its drawing: each item's drawn bounds (a path's own curve, a text's measured lines, its groups' place, turn and scale and the spin or drift the painter samples at the same moment applied, one faded out asking nothing) widened to at least 28 points, the topmost winning, a pointing hand on hover, each an accessibility button named by its label, held while the agent answers |

struct FaceCanvasAsks: View {
    typealias Item = PartFace.Canvas.Item

    struct Target: Identifiable {
        let id: Int
        let frame: CGRect
        let label: String
        let call: PartFace.Call?
        let held: String?
    }

    let canvas: PartFace.Canvas
    let ask: (PartFace.Call) -> Void
    let asking: Bool
    let time: Double
    let still: Bool

    var body: some View {
        GeometryReader { proxy in
            let k = Double(proxy.size.width) / canvas.width
            ZStack(alignment: .topLeading) {
                ForEach(Self.targets(canvas, time: time, still: still)) { target in
                    let frame = Self.reached(target.frame, k)
                    Button {
                        if let call = target.call { ask(call) }
                    } label: {
                        Color.clear.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .frame(width: frame.width, height: frame.height)
                    .position(x: frame.midX, y: frame.midY)
                    .disabled(asking || target.held != nil || target.call == nil)
                    .accessibilityLabel(Text(target.label))
                    #if os(macOS)
                    .pointerStyle(.link)
                    .help(target.held.map { target.label + " (held: " + $0 + ")" } ?? target.label)
                    #endif
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
        }
    }

    static func targets(_ canvas: PartFace.Canvas, time: Double, still: Bool) -> [Target] {
        var targets: [Target] = []
        func walk(_ items: [Item], _ place: CGAffineTransform, _ shown: Double) {
            for item in items {
                let stirred = FaceCanvasPainter.stirred(item, time: time, still: still)
                let seen = shown * stirred.fade, moved = stirred.place.concatenating(place)
                if let ask = item.ask, seen > 0.05, let frame = Self.bounds(item, moved) {
                    targets.append(Target(id: targets.count, frame: frame, label: item.askLabel, call: ask.call, held: ask.held))
                }
                if item.kind == "group" { walk(item.items ?? [], Self.inner(item, moved), seen) }
            }
        }
        walk(canvas.items, .identity, 1)
        return targets
    }

    static func reached(_ frame: CGRect, _ k: Double) -> CGRect {
        let width = Double(frame.width) * k, height = Double(frame.height) * k
        let wider = Swift.max(0, (PartFace.Ask.reach - width) / 2), taller = Swift.max(0, (PartFace.Ask.reach - height) / 2)
        return CGRect(x: Double(frame.minX) * k - wider, y: Double(frame.minY) * k - taller, width: width + 2 * wider, height: height + 2 * taller)
    }

    private static func inner(_ group: Item, _ place: CGAffineTransform) -> CGAffineTransform {
        let scale = group.scale ?? 1
        return place.translatedBy(x: group.x ?? 0, y: group.y ?? 0).rotated(by: (group.rotate ?? 0) * Double.pi / 180)
            .scaledBy(x: scale, y: scale)
    }

    private static func bounds(_ item: Item, _ place: CGAffineTransform) -> CGRect? {
        guard item.kind == "group" else { return local(item)?.applying(place) }
        let frames = (item.items ?? []).compactMap { bounds($0, inner(item, place)) }
        guard let first = frames.first else { return nil }
        return frames.dropFirst().reduce(first) { $0.union($1) }
    }

    private static func local(_ item: Item) -> CGRect? {
        let pad = (item.line ?? 1) / 2
        switch item.kind {
        case "rect", "ellipse", "image":
            guard let x = item.x, let y = item.y, let w = item.w, let h = item.h else { return nil }
            return CGRect(x: x, y: y, width: w, height: h)
        case "line":
            guard let x1 = item.x1, let y1 = item.y1, let x2 = item.x2, let y2 = item.y2 else { return nil }
            return CGRect(x: min(x1, x2), y: min(y1, y2), width: abs(x2 - x1), height: abs(y2 - y1)).insetBy(dx: -pad, dy: -pad)
        case "path":
            return FaceCanvasPainter.path(item, 1).map { $0.cgPath.boundingBoxOfPath.insetBy(dx: -pad, dy: -pad) }
        case "arc":
            guard let cx = item.cx, let cy = item.cy, let r = item.r else { return nil }
            return CGRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r).insetBy(dx: -pad, dy: -pad)
        case "text":
            guard let x = item.x, let y = item.y, let words = item.text else { return nil }
            let size = item.size ?? 13
            let lines = words.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            let width = min(FaceCanvasText.widest(item), item.width ?? .infinity)
            let height = size * 1.25 + Double(lines.count - 1) * FaceCanvasText.pitch(item)
            let lead = item.anchor == "middle" ? 0.5 : item.anchor == "end" ? 1.0 : 0
            return CGRect(x: x - width * lead, y: y - size * 0.625, width: width, height: height)
        case "symbol":
            guard let x = item.x, let y = item.y, let size = item.size else { return nil }
            return CGRect(x: x - size / 2, y: y - size / 2, width: size, height: size)
        default:
            return nil
        }
    }
}
