import CoreGraphics
import SwiftUI
// Blueprint: | `FaceMeterBar.swift` | Visual share-of-whole meter in a row: a round-capped run in the row's ink on the family's track (the quiet ink, stronger under Increase Contrast), at least a dot above 0, nothing at 0 or when the share is not a number, starting where its start says, every share clamped to the whole so nothing undefined reaches a frame |

struct FaceMeterBar: View {
    private static let width: CGFloat = 72
    private static let height: CGFloat = 6
    let meter: PartFace.Row.Meter
    let ink: AnyShapeStyle
    @Environment(\.faceStyle) private var style
    @Environment(\.faceSecondaryInk) private var quiet
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let whole = meter.max > 0 ? meter.max : 1
        let start = Self.share(meter.start ?? 0, of: whole)
        let length = min(Self.share(meter.value, of: whole), 1 - start)
        let barWidth = min(Self.width, max(Self.height, Self.width * length))
        let offset = min(max(0, Self.width - barWidth), Self.width * start)
        ZStack(alignment: .leading) {
            Capsule().fill(FaceInk(style, quiet: quiet, contrast: contrast).track)
            if length > 0 {
                Capsule().fill(ink).frame(width: barWidth).offset(x: offset)
            }
        }
        .frame(width: Self.width, height: Self.height)
        .accessibilityHidden(true)
    }

    private static func share(_ part: Double, of whole: Double) -> Double {
        let share = part / whole
        return share.isNaN ? 0 : min(max(share, 0), 1)
    }
}
