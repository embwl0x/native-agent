import SwiftUI
// Blueprint: | `FaceChartKey.swift` | A chart's key, drawn by the face rather than Swift Charts: one entry per series or part, each its swatch drawn as its mark (a symbol for a point series of several, a line on its dash for a line or area, an area's wash under that line, a dot for a sector's part, a block for a bar) in its own ink beside its name in caption type and the quiet ink and, for a ring's parts, its share with steady digits; across in one line where it fits, else down; an entry with words of its own (a part worth 0, which has no slice to speak) one accessibility element saying them, every other entry hidden from assistive tools, since its mark already speaks |

struct FaceChartKey: View {
    enum Swatch { case symbol, line, area, washed, dot, block }

    static let symbolNames = ["circle.fill", "square.fill", "triangle.fill", "diamond.fill", "pentagon.fill", "plus", "xmark", "asterisk"]
    static let swatchWidth: CGFloat = 22

    let labels: [String]
    let colours: [Color]
    let swatch: Swatch
    var shares: [String]? = nil
    var spoken: [String?]? = nil
    let down: Bool
    @Environment(\.faceStyle) private var style
    @Environment(\.faceSecondaryInk) private var quietInk
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let ink = FaceInk(style, quiet: quietInk, contrast: contrast)
        let marks = ForEach(Array(labels.enumerated()), id: \.offset) { index, label in
            let words = spoken.flatMap { index < $0.count ? $0[index] : nil }
            HStack(spacing: NativeAgentSpacing.xs) {
                mark(index, index < colours.count ? colours[index] : ink.lead)
                Text(label).font(style.caption).foregroundStyle(ink.quiet).lineLimit(1)
                if let shares, index < shares.count {
                    Text(shares[index]).font(style.caption.monospacedDigit()).foregroundStyle(ink.quiet).lineLimit(1)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityValue(words ?? "")
            .accessibilityHidden(words == nil)
        }
        return ViewThatFits(in: .horizontal) {
            if !down { HStack(spacing: NativeAgentSpacing.md) { marks } }
            VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) { marks }
        }
    }

    @ViewBuilder private func mark(_ index: Int, _ hue: Color) -> some View {
        switch swatch {
        case .symbol:
            Image(systemName: Self.symbolNames[index % Self.symbolNames.count]).font(.system(size: FaceInk.dot, weight: .bold)).foregroundStyle(hue)
                .frame(width: 12, height: FaceInk.dot)
        case .line, .area, .washed:
            ZStack(alignment: .top) {
                if swatch != .line {
                    RoundedRectangle(cornerRadius: 1, style: .continuous).fill(hue.opacity(swatch == .area ? 0.62 : 0.22))
                }
                Path { path in
                    path.move(to: CGPoint(x: FaceInk.stroke / 2, y: FaceInk.stroke / 2))
                    path.addLine(to: CGPoint(x: Self.swatchWidth - FaceInk.stroke / 2, y: FaceInk.stroke / 2))
                }
                .stroke(hue, style: StrokeStyle(lineWidth: FaceInk.stroke, lineCap: .round, dash: FaceChartView.dash(index)))
                .offset(y: swatch == .line ? (FaceInk.dot - FaceInk.stroke) / 2 : 0)
            }
            .frame(width: Self.swatchWidth, height: FaceInk.dot)
        case .dot:
            Circle().fill(hue).frame(width: FaceInk.dot, height: FaceInk.dot)
        case .block:
            RoundedRectangle(cornerRadius: 2, style: .continuous).fill(hue).frame(width: 10, height: FaceInk.dot)
        }
    }
}
