import Observation
import Foundation
import NativeAgentShared
import SwiftUI
// Blueprint: | `InboxStore.swift` | Inbox; the Mac's routed alert is the phone's only inbox alert |


@MainActor
@Observable
final class InboxStore {
    var items: [InboxItemRecord] { iCloudSyncEngine.shared.inboxItems }

    func applySyncedInboxFromSnapshot() {
        NSLog("[InboxStore] refresh via iCloud fetched=%d", iCloudSyncEngine.shared.inboxItems.count)
    }
}
