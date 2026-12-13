import CoreGraphics
import SwiftUI
import NativeAgentShared
// Blueprint: | `MobileTableSlice.swift` | Canvas preview of a Table slice |

struct MobileTableSlice: View {
    let block: PartFace.Block
    let push: (MobileFaceDestination) -> Void
    @ScaledMetric(relativeTo: .body) private var textScale: CGFloat = 1

    var body: some View {
        MobileDeskBoard.drawing(MobileDeskBoard.standingTable, unavailable: block.alt ?? PartFace.Block.updateNote) { document, table in
            BoardSliceView(document: document, cards: table.cards ?? [:], ids: block.ids,
                           textScale: textScale, palette: MobileDeskBoard.palette(textScale: textScale)) {
                push(.table(block.ids))
            }
        }
    }
}
