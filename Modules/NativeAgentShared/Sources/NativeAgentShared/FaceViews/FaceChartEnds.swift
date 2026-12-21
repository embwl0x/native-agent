import SwiftUI
// Blueprint: | `FaceChartEnds.swift` | A chart's direct labels: each series named at the end of its own line, the name in medium caption type (cut at the end past 40% of the plot's width, the line itself speaking the whole name) on the label plate behind a short stroke of its own ink and dash, its trailing edge at the line's last point and its foot a small step above it, or its head a small step below it when above would leave the plot's top (so a name never rises into the axis title); each label measured as drawn at the current type size and shown only when every series has a drawable end and every label lies wholly inside the plot clear of every other, else none shown and the chart told so, so it draws its key beneath instead; hidden from assistive tools |

struct FaceChartEnds: View {
    struct End {
        let name: String
        let index: Int
        let colour: Color
        let at: CGPoint
    }

    static let gap: CGFloat = 2
    static let swatch: CGFloat = 12

    let ends: [End]
    let expected: Int
    let plot: CGRect
    @Binding var collide: Bool
    @Environment(\.faceStyle) private var style
    @Environment(\.faceSecondaryInk) private var quietInk
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var sizes: [Int: CGSize] = [:]

    private func under(_ place: Int) -> Bool {
        guard let size = sizes[place] else { return false }
        return ends[place].at.y - NativeAgentSpacing.xs - size.height < plot.minY
    }

    private func foot(_ place: Int) -> CGPoint {
        let end = ends[place]
        let height = under(place) ? (sizes[place]?.height ?? 0) : 0
        return CGPoint(x: end.at.x, y: end.at.y + (height > 0 ? NativeAgentSpacing.xs + height : -NativeAgentSpacing.xs))
    }

    private var boxes: [CGRect]? {
        var boxes: [CGRect] = []
        for place in ends.indices {
            guard let size = sizes[place] else { return nil }
            let foot = foot(place)
            boxes.append(CGRect(x: foot.x - size.width, y: foot.y - size.height, width: size.width, height: size.height))
        }
        return boxes
    }

    private var clear: Bool {
        guard ends.count == expected, expected > 0, let boxes else { return false }
        let inside = boxes.allSatisfy { plot.contains($0) }
        let apart = boxes.indices.allSatisfy { one in
            boxes.indices.allSatisfy { other in one >= other || !boxes[one].insetBy(dx: -Self.gap, dy: -Self.gap).intersects(boxes[other]) }
        }
        return inside && apart
    }

    var body: some View {
        let ink = FaceInk(style, quiet: quietInk, contrast: contrast)
        let clear = self.clear
        ZStack(alignment: .topLeading) {
            ForEach(Array(ends.enumerated()), id: \.offset) { place, end in
                HStack(spacing: NativeAgentSpacing.xs) {
                    Path { path in
                        path.move(to: CGPoint(x: FaceInk.stroke / 2, y: FaceInk.stroke / 2))
                        path.addLine(to: CGPoint(x: Self.swatch - FaceInk.stroke / 2, y: FaceInk.stroke / 2))
                    }
                    .stroke(end.colour, style: StrokeStyle(lineWidth: FaceInk.stroke, lineCap: .round, dash: FaceChartView.dash(end.index)))
                    .frame(width: Self.swatch, height: FaceInk.stroke)
                    Text(end.name).font(style.caption.weight(.medium)).foregroundStyle(.primary).lineLimit(1).truncationMode(.tail)
                }
                .padding(.horizontal, NativeAgentSpacing.xs).padding(.vertical, 1)
                .background(ink.plate, in: RoundedRectangle(cornerRadius: FaceInk.chip, style: .continuous))
                .onGeometryChange(for: CGSize.self) { $0.size } action: { sizes[place] = $0 }
                .frame(width: max(0, plot.width * 0.4), alignment: .trailing)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 0, height: 0, alignment: .bottomTrailing)
                .position(foot(place))
                .opacity(clear ? 1 : 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: !clear, initial: true) { _, now in collide = now }
    }
}
