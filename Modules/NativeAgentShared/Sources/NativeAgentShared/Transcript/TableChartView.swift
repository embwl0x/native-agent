import SwiftUI
// Blueprint: | `TableChartView.swift` | `TableChartView`: a transcript table seen as its chart (`TableChart`), the same for every door: moments and a few short names on the chart family's own axes (`FaceChartView`) in the cells' own words, one chart a measure sharing the pointer, other names as lying bars (`TableChartRows`), in the order the table stands in; a name is a row, so pointing says it, holding a point asks about its cell, a right-click's menu is that row's, and a row gone to is pointed at where it is drawn |

public struct TableChartView<Items: View>: View {
    private let chart: TableChart
    private let sequence: [Int]
    private let sought: Int?
    private let landed: (Int, CGRect) -> Void
    private let ask: (@MainActor (Int, FaceAttention) -> Void)?
    private let menu: ((() -> Void)?) -> Items
    @State private var attention: FaceAttention

    private static var link: String { "row" }
    private static var shorter: CGFloat { 128 }

    public init(_ chart: TableChart, sequence: [Int], sought: Int? = nil, landed: @escaping (Int, CGRect) -> Void = { _, _ in },
                selection: FaceAttention? = nil, ask: (@MainActor (Int, FaceAttention) -> Void)? = nil, @ViewBuilder menu: @escaping ((() -> Void)?) -> Items) {
        _attention = State(initialValue: selection ?? FaceAttention())
        self.chart = chart
        self.sequence = sequence
        self.sought = sought
        self.landed = landed
        self.ask = ask
        self.menu = menu
    }

    public var body: some View {
        let rows = chart.rows(in: sequence)
        drawn(rows)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { FaceAttentionGround(attention: attention) }
            .modifier(TableChartMenu(attention: attention, asks: ask != nil, menu: menu))
            .environment(attention)
            .onChange(of: sought, initial: true) { _, row in
                if let row, let name = chart.names[row] {
                    attention.point(name, link: chart.form == .lying ? nil : Self.link, x: chart.place(row), by: "sought")
                }
            }
            .onChange(of: chart, initial: true) { _, chart in heed(attention, chart) }
    }

    private func heed(_ attention: FaceAttention, _ chart: TableChart) {
        guard let ask else { return }
        attention.asks = { [weak attention] name in
            if let attention, let row = chart.row(named: name) { ask(row, attention) }
        }
    }

    @ViewBuilder private func drawn(_ rows: [Int]) -> some View {
        if chart.form == .lying {
            TableChartRows(chart: chart, rows: rows, sought: sought, landed: landed)
        } else {
            VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
                ForEach(chart.measures.indices, id: \.self) { index in
                    let drawing = chart.drawing(chart.measures[index], rows: rows, link: Self.link)
                    FaceChartView(chart: drawing.chart, written: drawing.words,
                                  tall: chart.measures.count > 1 ? Self.shorter : FaceChartView.height)
                }
            }
            .background { if let sought, chart.holds(sought) { TableChartLanding(row: sought, landed: landed) } }
        }
    }
}

private struct TableChartMenu<Items: View>: ViewModifier {
    let attention: FaceAttention
    let asks: Bool
    let menu: ((() -> Void)?) -> Items

    func body(content: Content) -> some View {
        let name = asks ? attention.name : nil
        content.contentShape(Rectangle()).contextMenu { menu(asking(about: name, point: attention.currentPoint)) }
    }

    private func asking(about name: String?, point: InHand.Point?) -> (() -> Void)? {
        guard let name else { return nil }
        return { attention.ask(about: name, point: point) }
    }
}

extension TableChart {
    func place(_ row: Int) -> PartFace.Chart.X? {
        switch form {
        case .line: moments[row].map(PartFace.Chart.X.number)
        case .standing: names[row].map(PartFace.Chart.X.label)
        case .lying: nil
        }
    }

    func drawing(_ measure: Measure, rows: [Int], link: String) -> (chart: PartFace.Chart, words: FaceChartWords) {
        let placed = rows.compactMap { row in place(row).map { (row: row, x: $0, name: names[row] ?? "") } }
        let about = PartFace.Chart.Series.About.points(Dictionary(placed.map { ($0.name, $0.x) }) { first, _ in first })
        let series = measure.series.map { series in
            PartFace.Chart.Series(name: series.name, points: placed.map { PartFace.Chart.Point(x: $0.x, y: series.values[$0.row] ?? .infinity) },
                                  about: about)
        }
        let cells = measure.series.map { series in Dictionary(placed.map { ($0.x, words($0.row, series.column)) }) { first, _ in first } }
        var places: [Double: String] = [:]
        for (_, x, name) in placed { if let x = x.numeric { places[x] = name } }
        return (PartFace.Chart(mark: form == .line ? "line" : "bar", y: measure.series.count == 1 ? measure.series[0].name : nil, series: series,
                               stack: form == .line ? nil : "grouped", link: link),
                FaceChartWords(columns: measure.series.map(\.column), cells: cells, places: places, order: placed.map(\.name), unit: measure.unit))
    }
}
