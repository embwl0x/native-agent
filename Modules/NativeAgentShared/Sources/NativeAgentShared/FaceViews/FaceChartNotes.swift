import Charts
import SwiftUI
// Blueprint: | `FaceChartNotes.swift` | A chart's reference labels, placed by the face rather than Swift Charts so none sits on another: each reference's label (its words, else its value or ends; in small multiples the given words and movable labels) in medium caption type in its tone's ink (quiet when it names none or `secondary`) on the label plate, cut at the plot's width, a callout's above its dot (else below it), a line across's above it at the plot's leading edge (else below), a band's inside its top trailing corner, a line up's and an x range's at the plot's top over its x; each measured as drawn and set at its first spot inside the plot clear of every label already set (callouts first), else on the next free row of the plot, else at its own spot; only the grips stay up while the pointer rests, with keys and VoiceOver on the same slider |

struct FaceChartNotes: View {
    enum Spot {
        case top(CGFloat)
        case above(CGPoint)
        case line(CGFloat)
        case corner(CGFloat)
    }

    struct Note {
        let words: String
        let ink: AnyShapeStyle
        let spot: Spot
        var clear = 1.0
        var rule: PartFace.Chart.Reference?
    }

    static let gap: CGFloat = 2

    let proxy: ChartProxy
    let notes: [Note]
    @Environment(\.chartHand) private var owner
    let plot: CGRect
    let yielding: Bool
    @Environment(\.faceStyle) private var style
    @Environment(\.faceSecondaryInk) private var quietInk
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var sizes: [Int: CGSize] = [:]

    static func notes<X: Plottable>(_ references: [PartFace.Chart.Reference], x pick: (PartFace.Chart.X) -> X?, proxy: ChartProxy,
                                    origin: CGPoint, ink: FaceInk, labelledOnly: Bool = false,
                                    clear: (PartFace.Chart.Reference) -> Double = { _ in 1 }) -> [Note] {
        func across(_ value: X) -> CGFloat? { proxy.position(forX: value).map { origin.x + $0 } }
        func up(_ value: Double) -> CGFloat? { proxy.position(forY: value).map { origin.y + $0 } }
        func note(_ reference: PartFace.Chart.Reference) -> Note? {
            if labelledOnly && reference.label == nil && reference.grip == nil { return nil }
            if [reference.y, reference.from, reference.to, reference.at?.y].contains(where: { $0.map { !$0.isFinite } ?? false }) { return nil }
            let tone = reference.tone
            let tint = tone == "accent" ? ink.lead : ink.status(tone) ?? ink.rule
            let shade = tone == nil || tone == "secondary" ? ink.quiet : AnyShapeStyle(tint)
            if let at = reference.at {
                guard let x = pick(at.x).flatMap({ across($0) }), let y = up(at.y) else { return nil }
                return Note(words: reference.label ?? PartFace.amount(at.y), ink: shade, spot: .above(CGPoint(x: x, y: y)))
            }
            if let span = reference.span {
                guard span.count == 2, let from = pick(span[0]).flatMap({ across($0) }), let to = pick(span[1]).flatMap({ across($0) }) else { return nil }
                return Note(words: reference.label ?? span.map(\.words).joined(separator: "\u{2013}"), ink: shade, spot: .top((from + to) / 2))
            }
            if let y = reference.y {
                guard let at = up(y) else { return nil }
                return Note(words: reference.label ?? PartFace.amount(y), ink: shade, spot: .line(at))
            }
            if let from = reference.from, let to = reference.to {
                guard let low = up(from), let high = up(to) else { return nil }
                return Note(words: reference.label ?? PartFace.amount(from) + "\u{2013}" + PartFace.amount(to), ink: shade, spot: .corner(min(low, high)))
            }
            guard let given = reference.x, let x = pick(given).flatMap({ across($0) }) else { return nil }
            return Note(words: reference.label ?? given.words, ink: shade, spot: .top(x))
        }
        return references.compactMap { reference in
            note(reference).map { given in
                var note = given
                note.clear = clear(reference)
                if reference.grip != nil { note.rule = reference }
                return note
            }
        }
    }

    private func spots(_ note: Note, _ size: CGSize) -> [CGPoint] {
        let step = size.height + Self.gap
        func clamp(_ x: CGFloat) -> CGFloat { min(max(x, plot.minX), max(plot.minX, plot.maxX - size.width)) }
        let x: CGFloat, first: [CGFloat]
        switch note.spot {
        case .top(let at): x = clamp(at - size.width / 2); first = []
        case .above(let point): x = clamp(point.x - size.width / 2); first = [point.y - NativeAgentSpacing.xs - size.height, point.y + NativeAgentSpacing.xs]
        case .line(let y): x = clamp(plot.minX + Self.gap); first = [y - Self.gap - size.height, y + Self.gap]
        case .corner(let y): x = clamp(plot.maxX - Self.gap - size.width); first = [y + Self.gap]
        }
        let rows = step > 0 ? Array(stride(from: plot.minY + Self.gap, through: plot.maxY - size.height, by: step)) : []
        return (first + rows).map { CGPoint(x: x, y: $0) }
    }

    private var boxes: [Int: CGRect] {
        var set: [Int: CGRect] = [:]
        let order = notes.indices.filter { isAbove($0) } + notes.indices.filter { !isAbove($0) }
        for place in order {
            guard let size = sizes[place] else { continue }
            let candidates = spots(notes[place], size).map { CGRect(origin: $0, size: size) }
            let inside = candidates.filter { $0.minY >= plot.minY && $0.maxY <= plot.maxY }
            let free = inside.first { box in !set.values.contains { $0.insetBy(dx: -Self.gap, dy: -Self.gap).intersects(box) } }
            set[place] = free ?? inside.first ?? candidates.first
        }
        return set
    }

    private func isAbove(_ place: Int) -> Bool {
        if case .above = notes[place].spot { return true }
        return false
    }

    var body: some View {
        let ink = FaceInk(style, quiet: quietInk, contrast: contrast)
        let boxes = self.boxes
        ZStack(alignment: .topLeading) {
            ForEach(Array(notes.enumerated()), id: \.offset) { place, note in
                let box = boxes[place]
                let moves = note.rule?.grip != nil && owner != nil
                let label = HStack(spacing: NativeAgentSpacing.xs) {
                    if moves { Image(systemName: note.rule?.y == nil ? "arrow.left.and.right" : "arrow.up.and.down") }
                    Text(note.words).lineLimit(1)
                }
                .font(style.caption.weight(.medium)).foregroundStyle(note.ink)
                .padding(.horizontal, NativeAgentSpacing.xs).padding(.vertical, moves ? 3 : 1)
                .background(ink.plate, in: RoundedRectangle(cornerRadius: FaceInk.chip, style: .continuous))
                .onGeometryChange(for: CGSize.self) { $0.size } action: { sizes[place] = $0 }
                Group {
                    if let owner, let rule = note.rule, let grip = rule.grip {
                        label.modifier(FaceChartGrip(rule: rule, grip: grip, owner: owner, proxy: proxy))
                    } else { label.allowsHitTesting(false).accessibilityHidden(true) }
                }
                .frame(width: max(0, plot.width), alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .position(x: (box?.minX ?? plot.minX) + plot.width / 2, y: box?.midY ?? plot.minY)
                .opacity(box == nil || (yielding && !moves) ? 0 : note.clear)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
