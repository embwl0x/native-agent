import Foundation
// Blueprint: | `FaceChartScale.swift` | `FaceChartScale`: the chart family's numbers that never overflow: an extent over the finite values given (halved gaps before subtracting, so a bar's half-step padding stays finite; a single value widened by a hundredth of its size or by 1, whichever is larger, every end held to the largest finite number), x ticks at a round step chosen so the labels drawn (the last x among them) never number more than asked, and the nearest of a chart's x values to a pointer, so a cursor rests on an x the data holds |

enum FaceChartScale {
    static func held(_ number: Double) -> Double {
        min(max(number, -.greatestFiniteMagnitude), .greatestFiniteMagnitude)
    }

    static func extent(_ values: [Double], padded: Bool = false) -> ClosedRange<Double> {
        let finite = values.filter(\.isFinite)
        guard let low = finite.min(), let high = finite.max() else { return 0...1 }
        guard high > low else {
            let room = max(abs(low) / 100, 1)
            return held(low - room)...held(high + room)
        }
        guard padded else { return low...high }
        let sorted = Set(finite).sorted()
        let half = zip(sorted, sorted.dropFirst()).map { $1 / 2 - $0 / 2 }.filter { $0.isFinite && $0 > 0 }.min() ?? 0
        return held(low - half)...held(high + half)
    }

    static func ticks(_ xs: [Double], wanted: Int) -> [Double] {
        let finite = xs.filter(\.isFinite)
        guard let low = finite.min(), let high = finite.max(), high > low else { return Array(Set(finite)) }
        let most = max(2, wanted)
        let raw = high / Double(most) - low / Double(most)
        guard raw.isFinite, raw > 0 else { return [low, high] }
        let unit = pow(10, log10(raw).rounded(.down))
        for power in 0..<4 {
            for factor in [1.0, 2, 5] {
                let step = unit * factor * pow(10, Double(power))
                let first = (low / step).rounded(.up) * step
                guard step.isFinite, step > 0, first.isFinite else { return [low, high] }
                var ticks: [Double] = []
                var next = first
                while next <= high, ticks.count <= most {
                    ticks.append(next)
                    next += step
                }
                if let last = ticks.last, high / 2 - last / 2 < step / 4 { ticks.removeLast() }
                ticks.append(high)
                if ticks.count <= most { return ticks }
            }
        }
        return [low, high]
    }

    static func nearest(_ x: Double, in xs: [Double]) -> Double? {
        xs.filter(\.isFinite).min { abs($0 / 2 - x / 2) < abs($1 / 2 - x / 2) }
    }
}
