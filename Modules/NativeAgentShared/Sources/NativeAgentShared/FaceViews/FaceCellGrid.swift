import SwiftUI
// Blueprint: | `FaceCellGrid.swift` | `FaceCellGrid`: a chart's `cell` mark drawn by the face itself: square cells on one pitch fitted in the same layout pass to the width it is offered (10 to 44 points, scrolling sideways when even 10 runs past it), on even 1.5-point gutters with the family's corner (smaller on small cells), each an opaque step of `FaceTone`'s lightness ramp from near the door's label plate to the inks' first series hue at full (each value's place found after scaling by the largest magnitude, so huge values never overflow, and every cell full when all values are equal), a missing value an empty cell outlined in a faint rule rather than filled, each row's name on the leading edge beside its row in the caption type and quiet ink (read with its row's values), the column names beneath every column or every few as their widths allow, and beneath them, held to the grid's own width, the ramp from the lowest value to the highest with the y's name and the x's name at the trailing end, on two lines when one would not fit |

struct FaceCellGrid: View {
    private static let gutter: CGFloat = 1.5
    private static let sides: ClosedRange<CGFloat> = 10...44
    private static let namesMost: CGFloat = 120
    private static let ramp: CGFloat = 64

    let chart: PartFace.Chart
    let names: FaceChartNames
    let legend: Bool
    @Binding var near: FaceChartSpot?
    @Environment(FaceAttention.self) private var attention: FaceAttention?
    @Environment(\.faceStyle) private var style
    @Environment(\.faceSecondaryInk) private var quietInk
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var drawn: CGFloat = 0
    @State private var across: CGFloat = 0

    private var ink: FaceInk { FaceInk(style, quiet: quietInk, contrast: contrast) }
    private var quiet: AnyShapeStyle { ink.quiet }
    private var rows: [String] { FaceChartView.distinct(chart.series.map(\.name)) }
    private var columns: [String] { FaceChartView.distinct(chart.series.flatMap { $0.points.map(\.x.words) }) }

    private var values: [String: [String: Double]] {
        var values: [String: [String: Double]] = [:]
        for series in chart.series {
            for point in series.points where values[series.name]?[point.x.words] == nil {
                values[series.name, default: [:]][point.x.words] = point.y
            }
        }
        return values
    }

    private var span: (low: Double, high: Double) {
        let all = chart.series.flatMap { $0.points.map(\.y) }.filter(\.isFinite)
        return (all.min() ?? 0, all.max() ?? 0)
    }

    var body: some View {
        let named = rows, across = columns, held = values, extent = span
        VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
            ViewThatFits(in: .horizontal) {
                grid(named, across, held, extent)
                ScrollView(.horizontal) { grid(named, across, held, extent) }
                    .fixedSize(horizontal: false, vertical: true)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { drawn = $0 }
            if legend || chart.x != nil || chart.y != nil { ViewThatFits(in: .horizontal) { key(extent, split: false); key(extent, split: true) }
                    .frame(width: drawn > 0 ? drawn : nil, alignment: .leading) }
        }
        .accessibilityElement(children: .contain)
    }

    private func grid(_ rows: [String], _ columns: [String], _ values: [String: [String: Double]], _ span: (low: Double, high: Double)) -> some View {
        let receding = FaceChartShade(names, pointed: attention?.name, each: true, raised: contrast == .increased)
        return Cells(rows: rows.count, columns: max(columns.count, 1), gap: NativeAgentSpacing.xs, sides: Self.sides, namesMost: Self.namesMost) {
            ForEach(rows, id: \.self) { row in
                Text(row).font(style.caption).foregroundStyle(quiet).lineLimit(1).truncationMode(.tail)
                    .accessibilityLabel(row + ": " + columns.compactMap { column in values[row]?[column].map { column + " " + PartFace.amount($0) } }
                        .joined(separator: ", "))
            }
            Canvas { context, size in
                paint(rows, columns, values, span, receding, in: context, size: size)
            }
            .accessibilityHidden(true)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { across = $0 }
            .contentShape(Rectangle())
            .modifier(FaceChartSense(link: chart.link, near: $near) { point in
                let pitch = across / CGFloat(max(columns.count, 1))
                guard pitch > 0, point.x >= 0, point.y >= 0 else { return nil }
                let column = Int(point.x / pitch), row = Int(point.y / pitch)
                guard columns.indices.contains(column), rows.indices.contains(row) else { return nil }
                guard let x = names.worded[columns[column]], let value = values[rows[row]]?[columns[column]], value.isFinite,
                      let index = chart.series.firstIndex(where: { $0.name == rows[row] }) else { return nil }
                return names.spot(index, at: x, y: value)
            })
        }
    }

    private func paint(_ rows: [String], _ columns: [String], _ values: [String: [String: Double]], _ span: (low: Double, high: Double),
                       _ receding: FaceChartShade, in plain: GraphicsContext, size: CGSize) {
        var context = plain
        let count = CGFloat(max(columns.count, 1)), pitch = size.width / count
        let ink = self.ink, scale = max(abs(span.low), abs(span.high))
        let low = span.low / scale, reach = span.high / scale - low
        let corner = min(FaceInk.corner, pitch * 0.2)
        for (r, row) in rows.enumerated() {
            for (c, column) in columns.enumerated() {
                let cell = CGRect(x: CGFloat(c) * pitch, y: CGFloat(r) * pitch, width: pitch, height: pitch)
                    .insetBy(dx: Self.gutter / 2, dy: Self.gutter / 2)
                context.opacity = receding.clear(row, words: column)
                let shape = Path(roundedRect: cell, cornerRadius: corner, style: .continuous)
                if let value = values[row]?[column], value.isFinite {
                    let share = (value / scale - low) / reach
                    let shade = reach > 0 && share.isFinite ? min(max(share, 0), 1) : 1
                    context.fill(shape, with: .color(FaceTone.shade(shade, inks: ink.inks)))
                } else {
                    context.stroke(shape, with: .color(ink.rule.opacity(0.5)), lineWidth: FaceInk.rule)
                }
            }
        }
        context.opacity = 1
        let names = columns.map { context.resolve(Text($0).font(style.caption).foregroundStyle(quiet)) }
        let widest = names.map { $0.measure(in: CGSize(width: CGFloat.infinity, height: .infinity)).width }.max() ?? 0
        let every = max(1, Int(((widest + NativeAgentSpacing.xs) / max(pitch, 1)).rounded(.up)))
        let line = CGFloat(rows.count) * pitch + NativeAgentSpacing.xs
        for (c, name) in names.enumerated() where c % every == 0 {
            let width = name.measure(in: CGSize(width: CGFloat.infinity, height: .infinity)).width
            let centre = min(max((CGFloat(c) + 0.5) * pitch, width / 2), size.width - width / 2)
            context.draw(name, at: CGPoint(x: centre, y: line), anchor: .top)
        }
    }

    @ViewBuilder private func key(_ span: (low: Double, high: Double), split: Bool) -> some View {
        let scale = HStack(spacing: NativeAgentSpacing.xs) {
            if let y = chart.y { Text(y).font(style.caption.weight(.medium)) }
            if legend {
                Text(PartFace.amount(span.low)).font(style.caption.monospacedDigit())
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(LinearGradient(gradient: FaceTone.ramp(ink.inks), startPoint: .leading, endPoint: .trailing))
                    .frame(width: Self.ramp, height: 6)
                    .accessibilityHidden(true)
                Text(PartFace.amount(span.high)).font(style.caption.monospacedDigit())
            }
        }
        let axis = chart.x.map { Text($0).font(style.caption.weight(.medium)) }
        Group {
            if split {
                VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
                    if let axis { axis.frame(maxWidth: .infinity, alignment: .trailing) }
                    scale
                }
            } else {
                HStack(spacing: NativeAgentSpacing.xs) {
                    scale
                    Spacer(minLength: NativeAgentSpacing.sm)
                    axis
                }
            }
        }
        .foregroundStyle(quiet)
        .lineLimit(1)
    }
}

private struct Cells: Layout {
    let rows: Int
    let columns: Int
    let gap: CGFloat
    let sides: ClosedRange<CGFloat>
    let namesMost: CGFloat

    private struct Laid {
        let names: CGFloat
        let pitch: CGFloat
        let size: CGSize
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        laid(proposal.width, subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let laid = laid(proposal.width, subviews)
        for (index, name) in subviews.prefix(rows).enumerated() {
            name.place(at: CGPoint(x: bounds.minX + laid.names, y: bounds.minY + laid.pitch * (CGFloat(index) + 0.5)), anchor: .trailing,
                       proposal: ProposedViewSize(width: laid.names, height: laid.pitch))
        }
        subviews.dropFirst(rows).first?.place(at: CGPoint(x: bounds.minX + laid.names + gap, y: bounds.minY), anchor: .topLeading,
                                              proposal: ProposedViewSize(width: laid.pitch * CGFloat(columns), height: laid.size.height))
    }

    private func laid(_ width: CGFloat?, _ subviews: Subviews) -> Laid {
        let named = subviews.prefix(rows).map { $0.sizeThatFits(.unspecified) }
        let names = min((named.map(\.width).max() ?? 0).rounded(.up), namesMost)
        let line = named.map(\.height).max() ?? 0
        let room = width.map { ($0 - names - gap) / CGFloat(columns) } ?? sides.lowerBound
        let pitch = room.isNaN ? sides.lowerBound : min(max(room, sides.lowerBound), sides.upperBound)
        return Laid(names: names, pitch: pitch,
                    size: CGSize(width: names + gap + pitch * CGFloat(columns), height: pitch * CGFloat(rows) + gap + line))
    }
}
