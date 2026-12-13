import SwiftUI
import NativeAgentShared
// Blueprint: | `MobileTablePage.swift` | Phone Table page and slice navigation |

struct MobileTablePage: View {
    let ids: [String]?
    @State private var overview = false
    @State private var pushed: MobileFaceDestination?

    var body: some View {
        AlivePage(title: "The table") {
            MobileDeskBoard.drawing(MobileDeskBoard.standingTable, unavailable: "This table revision’s drawing is unavailable.") { document, table in
                MobileDeskBoard(document: document, table: table, focus: overview ? nil : ids) { pushed = $0 }
                if ids != nil, !overview { Button("Show the whole table") { overview = true } }
            }
        }
        .navigationDestination(item: $pushed) { $0.view }
    }
}
