import SwiftUI
import NativeAgentShared
// Blueprint: | `MobileFacePage.swift` | Mounted phone page shell and page stack |

struct MobileFacePage: View {
    let page: String
    var style: AlivePageStyle = .pushed
    var openToday: (() -> Void)? = nil
    @State private var pushed: MobileFaceDestination?
    private let sync = iCloudSyncEngine.shared

    var body: some View {
        let face = sync.faces[page]?.face
        let title = openToday == nil ? (face?.title ?? QuietToolPage.page(named: page)?.title ?? page)
            : ShellSurface.desk.title(agentName: "", simple: true)
        AlivePage(title: title, line: face?.line, style: style) {
            if let openToday {
                Button(action: openToday) { AliveTitleControlWord("Today") }
                    .buttonStyle(.plain)
                    .accessibilityHint("Opens what waits on you today")
            }
        } content: {
            MobileFaceRows(page: page) { pushed = $0 }
            if openToday != nil {
                Section {
                    NavigationLink("Helpers") { MobileFacePage(page: "bots") }
                }
            }
        }
        .navigationDestination(item: $pushed) { $0.view }
        .refreshable {
            _ = await sync.refreshSnapshotGroup(.faces)
            switch page {
            case "desk": _ = await sync.refreshSnapshotGroup(.desk)
            case "inbox", "today": _ = await sync.refreshSnapshotGroup(.activity)
            default: break
            }
        }
    }
}
