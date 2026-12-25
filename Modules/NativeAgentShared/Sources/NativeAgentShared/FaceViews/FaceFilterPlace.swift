import CoreGraphics
import Observation
import SwiftUI
// Blueprint: | `FaceFilterPlace.swift` | Where a page's one filter field stands when its heading scrolls: over the gap the heading keeps for it, moving with the scroll, and at the top of the page with the scroll beginning under it while it is typed in or holds words; the same field throughout, so taking its place at the top never takes its focus |

@MainActor @Observable final class FaceFilterStand {
    nonisolated static let space = "face.filter"
    var gap: CGRect?
    var height: CGFloat = 0
}

struct FaceFilterGap: View {
    let stand: FaceFilterStand
    let held: Bool

    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: held ? 0 : stand.height)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(FaceFilterStand.space)) } action: { stand.gap = $0 }
            .accessibilityHidden(true)
    }
}

struct FaceFilterRoom: ViewModifier {
    let stand: FaceFilterStand
    let held: Bool

    func body(content: Content) -> some View { content.padding(.top, held ? stand.height : 0) }
}

struct FaceFilterPlace<Field: View>: View {
    let stand: FaceFilterStand
    let held: Bool
    let field: Field

    var body: some View {
        let y = held ? 0 : stand.gap?.minY ?? 0
        field
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { stand.height = $0 }
            .frame(width: stand.gap?.width, alignment: .leading)
            .offset(x: stand.gap?.minX ?? 0, y: y)
            .allowsHitTesting(y > -stand.height / 2)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .clipped()
            .accessibilitySortPriority(1)
    }
}
