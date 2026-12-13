import CoreGraphics
import SwiftUI
// Blueprint: | `FaceMeterBar.swift` | Visual share-of-whole meter in a row |

struct FaceMeterBar: View {
    private static let width: CGFloat = 72
    let meter: PartFace.Row.Meter
    let color: Color

    var body: some View {
        let whole = meter.max > 0 ? meter.max : 1
        let start = min(max((meter.start ?? 0) / whole, 0), 1)
        let length = min(max(meter.value / whole, 0), 1 - start)
        let barWidth = min(Self.width, max(2, Self.width * length))
        let offset = min(max(0, Self.width - barWidth), Self.width * start)
        ZStack(alignment: .leading) {
            Capsule().fill(.foreground.opacity(0.14))
            Capsule().fill(color).frame(width: barWidth).offset(x: offset)
        }
        .frame(width: Self.width, height: 6)
        .accessibilityHidden(true)
    }
}
