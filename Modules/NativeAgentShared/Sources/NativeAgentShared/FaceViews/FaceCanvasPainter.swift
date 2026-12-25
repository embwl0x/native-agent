import SwiftUI
import Synchronization
// Blueprint: | `FaceCanvasPainter.swift` | Paints a canvas scene at its drawn size with no scaled context, so text and symbols resolve at the size they show, its primary, secondary and tertiary the surface's own foreground levels (secondary and tertiary the door's quiet ink where it names one, so the HUD's third level is never fainter than its second; a colour the paint needs as a colour, for a glow, shadow or gradient stop, the door's lead ink for primary), a picture drawn upright through Core Graphics with its rows set top down, `good`, `warn` and `bad` the door's calm, trouble and bad inks; at a small scale no drawn stroke thinner than 1 point, no dot-sized shape (both sides above 0 and under 3 points) smaller than 3 points across (grown about its centre, a zero-width or zero-height shape left as it is) and no symbol under 8 points, the family's named inks (`grid`, `rule`, `track`, `calm`, `attention`, `series1` to `series12`) the same inks the drawn primitives wear, raised under Increase Contrast, and `accent` the primary ink: groups placed, rotated, scaled and clipped (a clip may fade along a line), a text kept to its width by truncating or shrinking (that fit kept in a store the painter is handed, for the words, font and size it was found at, so a settled moving text finds its fit once per scene and size, not each frame; a gradient text still measures its bounds each time it draws) and its broken lines one pitch apart, a path's lines, quadratic and cubic curves or a smooth curve through its points, each item's shape, paint or gradient, glow, shadow, blur, blend, dash and motion (a drift moving, scaling, turning and fading it between its drawn state and another, the spin and drift sampled once and shared with what is touched) at one moment, a mark in the user's hand standing where its control's value puts it, everything not about the name pointed at receding but still readable, a text's named words over a quiet dotted line and on a ground while pointed at, and an image drawn from the still it was handed (contain or cover, clipped to its corners; a quiet named box in the quiet ink while it loads, and one saying why when it is refused or failed to load); under Increase Contrast its words draw whole and nothing drawn is fainter than a quarter |

struct FaceCanvasPainter: Sendable {
    typealias Item = PartFace.Canvas.Item
    typealias Mark = FaceCanvasScene.Mark

    let time: Double
    let still: Bool
    let contrast: Bool
    var stills: [String: FaceSourceStills.State] = [:]
    var quiet: Color? = nil
    var fits: Fits? = nil
    var inks: FaceStyle.Inks = .system
    var name: String? = nil

    final class Fits: Sendable {
        struct Key: Hashable, Sendable {
            let words: String
            let size: Double
            let width: Double
            let k: Double
            let fit: String?
            let weight: String?
            let design: String?
            let mono: Bool?
            let tracking: Double?
        }

        private let shown = Mutex<[Key: (words: String, size: Double)]>([:])

        subscript(key: Key) -> (words: String, size: Double)? {
            get { shown.withLock { $0[key] } }
            set {
                shown.withLock { shown in
                    if shown.count >= 512 { shown.removeAll() }
                    shown[key] = newValue
                }
            }
        }
    }

    func paint(_ marks: [Mark], across room: CGFloat, of width: Double, in context: GraphicsContext) {
        for mark in marks { paint(mark, in: context, k: Double(room) / width, lit: name == nil) }
    }

    private func paint(_ mark: Mark, in context: GraphicsContext, k: Double, lit isLit: Bool) {
        let item = mark.item
        var layer = context
        let stirred = mark.moved(time: time, still: still)
        let bright = isLit || item.about == name || item.named?.contains { $0.about == name } == true
        if !stirred.place.isIdentity {
            layer.concatenate(CGAffineTransform(scaleX: 1 / k, y: 1 / k).concatenating(stirred.place).concatenating(CGAffineTransform(scaleX: k, y: k)))
        }
        layer.opacity *= mark.presence * seen(item) * pulse(item) * stirred.fade * (bright || item.kind == "group" ? 1 : receded(item))
        guard layer.opacity > 0 else { return }
        if item.kind == "group" {
            layer.translateBy(x: (item.x ?? 0) * k, y: (item.y ?? 0) * k)
            if let rotate = item.rotate { layer.rotate(by: .degrees(rotate)) }
            let inner = k * (item.scale ?? 1)
            if let clip = item.clip {
                let shape = clip.path(inner)
                if let fade = clip.fade, fade.from.count == 2, fade.to.count == 2 {
                    layer.clipToLayer { mask in
                        mask.fill(shape, with: .linearGradient(Gradient(colors: [.black, .clear]),
                                                               startPoint: CGPoint(x: fade.from[0] * inner, y: fade.from[1] * inner),
                                                               endPoint: CGPoint(x: fade.to[0] * inner, y: fade.to[1] * inner)))
                    }
                } else {
                    layer.clip(to: shape)
                }
            }
            lit(item, in: layer, k) { inside in
                for child in mark.children { paint(child, in: inside, k: inner, lit: bright) }
            }
            return
        }
        guard let was = mark.was else {
            lit(item, in: layer, k) { draw(item, in: $0, k) }
            return
        }
        var under = layer
        if mark.swap { under.opacity *= 1 - mark.fade }
        lit(was, in: under, k) { draw(was, in: $0, k) }
        var over = layer
        over.opacity *= mark.fade
        lit(item, in: over, k) { draw(item, in: $0, k) }
    }

    private func lit(_ item: Item, in context: GraphicsContext, _ k: Double, _ body: (GraphicsContext) -> Void) {
        var layer = context
        switch item.blend {
        case "plus": layer.blendMode = .plusLighter
        case "screen": layer.blendMode = .screen
        case "multiply": layer.blendMode = .multiply
        default: break
        }
        if let glow = item.glow, glow.radius > 0 {
            var halo = layer
            if let color = glow.color {
                halo.addFilter(.shadow(color: colour(color), radius: glow.radius * k, options: .shadowOnly))
            } else {
                halo.addFilter(.blur(radius: glow.radius * k))
            }
            halo.drawLayer { body($0) }
        }
        if let shadow = item.shadow {
            layer.addFilter(.shadow(color: shadow.color.map { colour($0) } ?? Color.black.opacity(0.3), radius: shadow.radius * k,
                                    x: (shadow.x ?? 0) * k, y: (shadow.y ?? 0) * k))
        }
        if let blur = item.blur, blur > 0 { layer.addFilter(.blur(radius: blur * k)) }
        guard item.kind == "group" || item.shadow != nil || (item.blur ?? 0) > 0 else {
            body(layer)
            return
        }
        layer.drawLayer { body($0) }
    }

    private func draw(_ item: Item, in context: GraphicsContext, _ k: Double) {
        switch item.kind {
        case "rect", "ellipse":
            guard let x = item.x, let y = item.y, let w = item.w, let h = item.h else { return }
            let frame = Self.least(CGRect(x: x * k, y: y * k, width: w * k, height: h * k))
            shape(item.kind == "rect" ? Path(roundedRect: frame, cornerRadius: (item.r ?? 0) * k, style: .continuous) : Path(ellipseIn: frame),
                  item, in: context, k)
        case "line":
            guard let x1 = item.x1, let y1 = item.y1, let x2 = item.x2, let y2 = item.y2 else { return }
            var path = Path()
            path.move(to: CGPoint(x: x1 * k, y: y1 * k))
            path.addLine(to: CGPoint(x: x2 * k, y: y2 * k))
            context.stroke(path, with: shading(item.stroke, box: path.boundingRect, k: k), style: stroke(item, k))
        case "path":
            guard let path = Self.path(item, k) else { return }
            shape(path, item, in: context, k)
        case "arc":
            guard let cx = item.cx, let cy = item.cy, let r = item.r, let from = item.from, let to = item.to else { return }
            let ring = CGRect(x: (cx - r) * k, y: (cy - r) * k, width: 2 * r * k, height: 2 * r * k)
            context.stroke(Self.arc(cx, cy, r, from, to, k), with: shading(item.stroke, box: ring, k: k, start: min(from, to)), style: stroke(item, k))
            sweep(item, in: context, k)
        case "text":
            guard let x = item.x, let y = item.y, let words = item.text else { return }
            named(item, in: context, k)
            let lead = FaceCanvasText.lead(item)
            let lines = words.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            let pitch = lines.count > 1 ? FaceCanvasText.pitch(item) : 0
            for (index, line) in lines.enumerated() where !line.isEmpty {
                glyphs(fitted(String(line), item, in: context, k),
                       at: CGPoint(x: x * k, y: (y + Double(index) * pitch) * k), anchor: UnitPoint(x: lead, y: 0.5), item, in: context, k)
            }
        case "symbol":
            guard let x = item.x, let y = item.y, let size = item.size, let name = item.name else { return }
            glyphs(Text(Image(systemName: name)).font(.system(size: max(size * k, Self.leastSymbol))), at: CGPoint(x: x * k, y: y * k), anchor: .center, item, in: context, k)
        case "image":
            guard let x = item.x, let y = item.y, let w = item.w, let h = item.h else { return }
            picture(item, in: CGRect(x: x * k, y: y * k, width: w * k, height: h * k), context, k)
        default:
            return
        }
    }

    private func named(_ item: Item, in context: GraphicsContext, _ k: Double) {
        for words in FaceCanvasText.names(item) {
            for frame in words.frames {
                let frame = CGRect(x: frame.minX * k, y: frame.minY * k, width: frame.width * k, height: frame.height * k)
                if words.name == name {
                    context.fill(Path(roundedRect: frame.insetBy(dx: -2, dy: -1), cornerRadius: FaceInk.chip, style: .continuous),
                                 with: .color(Color.primary.opacity(contrast ? 0.2 : 0.1)))
                }
                context.stroke(Path { path in
                    path.move(to: CGPoint(x: frame.minX, y: frame.maxY - FaceInk.rule))
                    path.addLine(to: CGPoint(x: frame.maxX, y: frame.maxY - FaceInk.rule))
                }, with: .style(ink("secondary")), style: StrokeStyle(lineWidth: FaceInk.rule, dash: [1, 2]))
            }
        }
    }

    private func picture(_ item: Item, in frame: CGRect, _ context: GraphicsContext, _ k: Double) {
        let shape = Path(roundedRect: frame, cornerRadius: (item.r ?? 0) * k, style: .continuous)
        var inside = context
        inside.clip(to: shape)
        guard let seen = item.seen, case .ready(let still)? = stills[seen.key], still.image.width > 0, still.image.height > 0 else {
            inside.fill(shape, with: .color((quiet ?? Color.primary).opacity(0.08)))
            guard let seen = item.seen else { return }
            let why: String? = if case .failed(let words)? = stills[seen.key] { words } else { seen.refused.map { "Not shown: " + $0 } }
            if why != nil || frame.height >= 28 {
                inside.draw(Text(why.map { seen.name + ". " + $0 } ?? seen.name).font(.system(size: 11)).foregroundStyle(ink("secondary")),
                            in: frame.insetBy(dx: 8, dy: 6))
            }
            return
        }
        let image = still.image
        let across = CGFloat(image.width), tall = CGFloat(image.height)
        let fill = item.fit == "cover" ? max(frame.width / across, frame.height / tall) : min(frame.width / across, frame.height / tall)
        let size = CGSize(width: across * fill, height: tall * fill)
        let placed = CGRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2, width: size.width, height: size.height)
        inside.withCGContext { cg in
            cg.interpolationQuality = .high
            cg.translateBy(x: placed.minX, y: placed.maxY)
            cg.scaleBy(x: 1, y: -1)
            cg.draw(image, in: CGRect(origin: .zero, size: placed.size))
        }
    }

    private func fitted(_ words: String, _ item: Item, in context: GraphicsContext, _ k: Double) -> Text {
        func line(_ words: String, _ size: Double) -> Text {
            var font = Font.system(size: size * k, weight: Self.weight(item.weight), design: Self.design(item.design))
            if item.mono == true { font = font.monospacedDigit() }
            var text = Text(words).font(font)
            if let tracking = item.tracking { text = text.tracking(tracking * k) }
            return text
        }
        func across(_ text: Text) -> Double { Double(context.resolve(text).measure(in: CGSize(width: 100_000, height: 100_000)).width) }
        let size = item.size ?? 13
        guard let width = item.width, width > 0 else { return line(words, size) }
        func found() -> (words: String, size: Double) {
            let room = width * k + 0.5
            var shown = size
            let natural = across(line(words, size))
            guard natural > room else { return (words, size) }
            if item.fit == "shrink" {
                let floor = min(size, PartFace.Canvas.shrinkFloor)
                var wide = natural
                while wide > room, shown > floor {
                    shown = max(floor, shown * room / wide * 0.98)
                    wide = across(line(words, shown))
                }
                if wide <= room { return (words, shown) }
            }
            let characters = Array(words)
            var low = 0, high = characters.count
            while low < high {
                let middle = (low + high + 1) / 2
                let cut = String(characters[..<middle]).trimmingCharacters(in: .whitespaces) + "\u{2026}"
                if across(line(cut, shown)) <= room { low = middle } else { high = middle - 1 }
            }
            return (String(characters[..<low]).trimmingCharacters(in: .whitespaces) + "\u{2026}", shown)
        }
        let key = Fits.Key(words: words, size: size, width: width, k: k, fit: item.fit, weight: item.weight, design: item.design,
                           mono: item.mono, tracking: item.tracking)
        if let known = fits?[key] { return line(known.words, known.size) }
        let fit = found()
        fits?[key] = fit
        return line(fit.words, fit.size)
    }

    private func shape(_ path: Path, _ item: Item, in context: GraphicsContext, _ k: Double) {
        let box = path.boundingRect
        if let fill = item.fill { context.fill(path, with: shading(fill, box: box, k: k)) }
        if item.stroke != nil || item.fill == nil { context.stroke(path, with: shading(item.stroke, box: box, k: k), style: stroke(item, k)) }
    }

    private func glyphs(_ line: Text, at point: CGPoint, anchor: UnitPoint, _ item: Item, in context: GraphicsContext, _ k: Double) {
        guard case .gradient? = item.color else {
            context.draw(line.foregroundStyle(ink(item.color?.words)), at: point, anchor: anchor)
            return
        }
        var resolved = context.resolve(line)
        let size = resolved.measure(in: CGSize(width: 100_000, height: 100_000))
        let box = CGRect(x: point.x - size.width * anchor.x, y: point.y - size.height * anchor.y, width: size.width, height: size.height)
        resolved.shading = shading(item.color, box: box, k: k)
        context.draw(resolved, at: point, anchor: anchor)
    }

    static func path(_ item: Item, _ k: Double) -> Path? {
        let points = item.points ?? []
        guard points.count >= 2, points[0].count == 2 else { return nil }
        func at(_ point: [Double], _ index: Int) -> CGPoint { CGPoint(x: point[index] * k, y: point[index + 1] * k) }
        var path = Path()
        path.move(to: at(points[0], 0))
        if item.smooth == true {
            let knots = points.filter { $0.count == 2 }.map { at($0, 0) }
            let n = knots.count, closed = item.closed == true
            for index in 0..<(closed ? n : n - 1) {
                let before = knots[closed ? (index - 1 + n) % n : max(0, index - 1)], from = knots[index]
                let to = knots[(index + 1) % n], after = knots[closed ? (index + 2) % n : min(n - 1, index + 2)]
                path.addCurve(to: to, control1: CGPoint(x: from.x + (to.x - before.x) / 6, y: from.y + (to.y - before.y) / 6),
                              control2: CGPoint(x: to.x - (after.x - from.x) / 6, y: to.y - (after.y - from.y) / 6))
            }
        } else {
            for point in points.dropFirst() {
                switch point.count {
                case 4: path.addQuadCurve(to: at(point, 2), control: at(point, 0))
                case 6: path.addCurve(to: at(point, 4), control1: at(point, 0), control2: at(point, 2))
                case 2: path.addLine(to: at(point, 0))
                default: continue
                }
            }
        }
        if item.closed == true { path.closeSubpath() }
        return path
    }

    static func arc(_ cx: Double, _ cy: Double, _ r: Double, _ from: Double, _ to: Double, _ k: Double) -> Path {
        var path = Path()
        path.addArc(center: CGPoint(x: cx * k, y: cy * k), radius: r * k, startAngle: .degrees(from - 90), endAngle: .degrees(to - 90),
                    clockwise: to < from)
        return path
    }

    private func stroke(_ item: Item, _ k: Double) -> StrokeStyle {
        let round = item.round == true
        let line = (item.line ?? 1) * k
        return StrokeStyle(lineWidth: line > 0 ? max(line, FaceInk.rule) : 0, lineCap: round ? .round : .butt, lineJoin: round ? .round : .miter,
                           dash: (item.dash ?? []).map { CGFloat($0 * k) }, dashPhase: march(item) * k)
    }

    private func shading(_ ink: PartFace.Canvas.Ink?, box: CGRect, k: Double, start: Double = 0) -> GraphicsContext.Shading {
        guard case .gradient(let paint)? = ink else { return .style(Self.ink(ink?.words, quiet: quiet, inks: inks, raised: contrast)) }
        let fades = paint.opacities.flatMap { $0.count == paint.colours.count ? $0 : nil } ?? paint.colours.map { _ in 1.0 }
        let colours = zip(paint.colours, fades).map { colour($0).opacity($1) }
        let locations = paint.stops.flatMap { $0.count == colours.count ? $0 : nil }
            ?? colours.indices.map { Double($0) / Double(max(1, colours.count - 1)) }
        let spectrum = Gradient(stops: zip(colours, locations).map { Gradient.Stop(color: $0, location: $1) })
        func point(_ pair: [Double]?, _ otherwise: CGPoint) -> CGPoint {
            guard let pair, pair.count == 2 else { return otherwise }
            return CGPoint(x: pair[0] * k, y: pair[1] * k)
        }
        let centre = CGPoint(x: box.midX, y: box.midY)
        switch paint.form {
        case .linear:
            return .linearGradient(spectrum, startPoint: point(paint.from, CGPoint(x: box.midX, y: box.minY)),
                                   endPoint: point(paint.to, CGPoint(x: box.midX, y: box.maxY)))
        case .radial:
            return .radialGradient(spectrum, center: point(paint.at, centre), startRadius: 0,
                                   endRadius: CGFloat(paint.r.map { $0 * k } ?? Double(max(box.width, box.height)) / 2))
        case .angular:
            return .conicGradient(spectrum, center: point(paint.at, centre), angle: .degrees((paint.start ?? start) - 90))
        }
    }

    private func pulse(_ item: Item) -> Double {
        guard !still, let motion = item.motion, motion.kind == "pulse", let period = motion.period, period > 0 else { return 1 }
        let low = motion.low ?? 0.4
        return low + (1 - low) * (0.5 + 0.5 * cos(2 * Double.pi * time / period))
    }

    private func march(_ item: Item) -> Double {
        guard !still, let motion = item.motion, motion.kind == "march", let speed = motion.speed else { return 0 }
        let cycle = (item.dash ?? []).reduce(0, +)
        return cycle > 0 ? -(time * speed).truncatingRemainder(dividingBy: cycle) : 0
    }

    private func receded(_ item: Item) -> Double {
        let words = item.kind == "text" || item.kind == "symbol"
        return contrast ? FaceAttention.recedesClearly : words ? FaceAttention.wordsRecede : FaceAttention.recedes
    }

    private func seen(_ item: Item) -> Double {
        let given = item.opacity ?? 1
        guard contrast, given > 0 else { return given }
        return item.kind == "text" || item.kind == "symbol" ? 1 : max(given, 0.25)
    }

    static func stirred(_ item: Item, time: Double, still: Bool) -> (place: CGAffineTransform, fade: Double) {
        guard !still, let motion = item.motion, motion.kind == "spin" || motion.kind == "drift", let period = motion.period, period > 0 else {
            return (.identity, 1)
        }
        let phase = (time / period).truncatingRemainder(dividingBy: 1)
        func about(_ pivot: CGPoint, _ turn: Double, _ grow: Double) -> CGAffineTransform {
            CGAffineTransform(translationX: -pivot.x, y: -pivot.y).concatenating(CGAffineTransform(scaleX: grow, y: grow))
                .concatenating(CGAffineTransform(rotationAngle: turn * Double.pi / 180)).concatenating(CGAffineTransform(translationX: pivot.x, y: pivot.y))
        }
        guard motion.kind == "drift" else {
            let pivot = motion.about.flatMap { $0.count == 2 ? CGPoint(x: $0[0], y: $0[1]) : nil } ?? centre(item)
            return (about(pivot, phase * 360, 1), 1)
        }
        let p = motion.loop == true ? phase : 0.5 - 0.5 * cos(2 * Double.pi * phase)
        let place = about(centre(item), (motion.rotate ?? 0) * p, 1 + ((motion.scale ?? 1) - 1) * p)
            .concatenating(CGAffineTransform(translationX: (motion.x ?? 0) * p, y: (motion.y ?? 0) * p))
        return (place, 1 + ((motion.opacity ?? 1) - 1) * p)
    }

    private func sweep(_ item: Item, in context: GraphicsContext, _ k: Double) {
        guard !still, let motion = item.motion, motion.kind == "sweep", let period = motion.period, period > 0,
              let cx = item.cx, let cy = item.cy, let r = item.r, let from = item.from, let to = item.to, from != to else { return }
        let span = abs(to - from)
        let length = min(span, max(12, span * 0.22))
        let head = (time / period).truncatingRemainder(dividingBy: 1) * (span + length)
        let low = max(0, head - length), high = min(span, head)
        guard high > low else { return }
        let forward = to > from
        let tail = forward ? from + head - length : from - head
        let gleam = Color.white.opacity(0.55)
        let stops: [Gradient.Stop] = forward
            ? [.init(color: gleam.opacity(0), location: 0), .init(color: gleam, location: length / 360),
               .init(color: .clear, location: min(1, length / 360 + 0.001))]
            : [.init(color: gleam, location: 0), .init(color: gleam.opacity(0), location: length / 360)]
        let path = forward ? Self.arc(cx, cy, r, from + low, from + high, k) : Self.arc(cx, cy, r, from - high, from - low, k)
        let shine = GraphicsContext.Shading.conicGradient(Gradient(stops: stops), center: CGPoint(x: cx * k, y: cy * k), angle: .degrees(tail - 90))
        var style = stroke(item, k)
        style.dash = []
        context.stroke(path, with: shine, style: style)
    }

    static let leastMark: CGFloat = 3
    static let leastSymbol: CGFloat = 8

    private static func least(_ frame: CGRect) -> CGRect {
        guard frame.width > 0, frame.height > 0, frame.width < leastMark, frame.height < leastMark else { return frame }
        return frame.insetBy(dx: min(0, (frame.width - leastMark) / 2), dy: min(0, (frame.height - leastMark) / 2))
    }

    private static func centre(_ item: Item) -> CGPoint {
        switch item.kind {
        case "rect", "ellipse":
            return CGPoint(x: (item.x ?? 0) + (item.w ?? 0) / 2, y: (item.y ?? 0) + (item.h ?? 0) / 2)
        case "arc":
            return CGPoint(x: item.cx ?? 0, y: item.cy ?? 0)
        case "line":
            return CGPoint(x: ((item.x1 ?? 0) + (item.x2 ?? 0)) / 2, y: ((item.y1 ?? 0) + (item.y2 ?? 0)) / 2)
        case "path":
            let points = (item.points ?? []).flatMap { $0.enumerated() }
            let xs = points.filter { $0.offset % 2 == 0 }.map { $0.element }, ys = points.filter { $0.offset % 2 == 1 }.map { $0.element }
            return CGPoint(x: ((xs.min() ?? 0) + (xs.max() ?? 0)) / 2, y: ((ys.min() ?? 0) + (ys.max() ?? 0)) / 2)
        default:
            return CGPoint(x: item.x ?? 0, y: item.y ?? 0)
        }
    }

    static func ink(_ words: String?, quiet: Color? = nil, inks: FaceStyle.Inks = .system, raised: Bool = false) -> AnyShapeStyle {
        switch words.flatMap(PartFace.Canvas.Paint.init) {
        case .rgba(let red, let green, let blue, let alpha)?:
            AnyShapeStyle(Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha))
        case .token("secondary")?: quiet.map { AnyShapeStyle($0) } ?? AnyShapeStyle(HierarchicalShapeStyle.secondary)
        case .token("tertiary")?: quiet.map { AnyShapeStyle($0) } ?? AnyShapeStyle(HierarchicalShapeStyle.tertiary)
        case .token(let word)?:
            (FaceTone.status(word, inks: inks) ?? FaceInk(inks: inks, quiet: quiet, raised: raised).token(word)).map { AnyShapeStyle($0) }
                ?? AnyShapeStyle(HierarchicalShapeStyle.primary)
        case nil: AnyShapeStyle(HierarchicalShapeStyle.primary)
        }
    }

    private func ink(_ words: String?) -> AnyShapeStyle { Self.ink(words, quiet: quiet, inks: inks, raised: contrast) }

    func colour(_ words: String) -> Color {
        switch PartFace.Canvas.Paint(words) {
        case .rgba(let red, let green, let blue, let alpha)?: Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha)
        case .token("secondary")?: quiet ?? Color.primary.opacity(0.6)
        case .token("tertiary")?: quiet ?? Color.primary.opacity(0.35)
        case .token(let word)?: FaceTone.status(word, inks: inks) ?? FaceInk(inks: inks, quiet: quiet, raised: contrast).token(word) ?? inks.lead
        case nil: inks.lead
        }
    }

    private static func weight(_ words: String?) -> Font.Weight {
        switch words {
        case "light": .light
        case "medium": .medium
        case "semibold": .semibold
        case "bold": .bold
        case "heavy": .heavy
        default: .regular
        }
    }

    private static func design(_ words: String?) -> Font.Design {
        switch words {
        case "rounded": .rounded
        case "mono": .monospaced
        case "serif": .serif
        default: .default
        }
    }
}
