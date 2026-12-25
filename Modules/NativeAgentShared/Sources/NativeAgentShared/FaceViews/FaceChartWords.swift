import Foundation
// Blueprint: | `FaceChartWords.swift` | What a chart's source wrote down, said by the chart in those very words: each value's own words by series and place, each numeric place's own words, the order its named places stand in, the unit its axis is labelled in, and which of its places are labelled so none meets the next |

struct FaceChartWords: Equatable {
    let columns: [Int]
    let cells: [[PartFace.Chart.X: String]]
    let places: [Double: String]
    let order: [String]
    let unit: TableUnit

    private static let letter: CGFloat = 6.5
    private static let gap: CGFloat = 12
    private static let assumed: CGFloat = 320
    private static let axis: CGFloat = 80

    func place(_ x: Double) -> String? { places[x] }

    @MainActor func tick(_ number: Double, step: Double) -> String {
        unit.around(FaceChartView.tick(number, step: step, short: !unit.after.contains(where: \.isLetter)))
    }

    func ticks(within width: CGFloat) -> [Double] {
        let all = places.keys.sorted()
        guard let first = all.first, let last = all.last, last > first else { return all }
        let room = max(1, (width > 0 ? width : Self.assumed) - Self.axis)
        func long(_ x: Double) -> CGFloat { CGFloat(places[x]?.count ?? 0) * Self.letter }
        let until = room - long(last) - Self.gap
        guard long(first) <= until else { return [last] }
        var shown = [first], reached = long(first)
        for x in all.dropFirst().dropLast() {
            let middle = room * CGFloat((x - first) / (last - first)), half = long(x) / 2
            guard middle - half >= reached + Self.gap, middle + half <= until else { continue }
            shown.append(x)
            reached = middle + half
        }
        return shown + [last]
    }
}
