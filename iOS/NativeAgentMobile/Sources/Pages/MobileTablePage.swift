import SwiftUI
import NativeAgentShared
// Blueprint: | `MobileTablePage.swift` | The table filling the screen, on what was asked for or whole, with everything on it as a list one touch away |

struct MobileTablePage: View {
    let ids: [String]?
    @State private var overview = false
    @State private var pushed: MobileFaceDestination?

    var body: some View {
        MobileDeskBoard.drawing(MobileDeskBoard.standingTable, unavailable: "The table hasn't reached this iPhone yet.") { document, table in
            MobileDeskBoard(document: document, table: table, focus: overview ? nil : ids) { pushed = $0 }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { AliveRoom() }
        .navigationTitle("The table")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if ids != nil, !overview {
                ToolbarItem(placement: .primaryAction) { Button("Show all") { overview = true } }
            }
            ToolbarItem(placement: .primaryAction) {
                Button { pushed = .page("desk") } label: { Label("As a list", systemImage: "list.bullet") }
            }
        }
        .navigationDestination(item: $pushed) { $0.view }
    }
}
