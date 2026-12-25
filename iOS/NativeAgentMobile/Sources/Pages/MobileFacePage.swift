import SwiftUI
import NativeAgentShared
// Blueprint: | `MobileFacePage.swift` | Mounted phone page shell and page stack |

struct MobileFacePage: View {
    let page: String
    @State private var pushed: MobileFaceDestination?
    private let sync = iCloudSyncEngine.shared

    var body: some View {
        let face = sync.faces[page]?.face
        AlivePage(title: face?.title ?? QuietToolPage.page(named: page)?.title ?? page, line: face?.line) {
            MobileFaceRows(page: page) { pushed = $0 }
        }
        .navigationDestination(item: $pushed) { $0.view }
        .task(id: page) { await readAccounts() }
        .refreshable {
            await readAccounts()
            await sync.refreshPages()
            switch page {
            case "desk": _ = await sync.refreshSnapshotGroup(.desk)
            case "inbox", "today": _ = await sync.refreshSnapshotGroup(.activity)
            default: break
            }
        }
    }

    private func readAccounts() async {
        guard page == "providers", PhoneHand.isInFront else { return }
        do { try await PhoneHand.shared.askForPages(openingProviders: true) }
        catch {
            if !Task.isCancelled { sync.syncError = "I couldn’t ask your Mac to check account usage." }
        }
    }
}
