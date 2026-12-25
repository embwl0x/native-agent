import NativeAgentShared
// Blueprint: | `NativeAgentEngine+Waiting.swift` | Give each waiting list published to the Mac face, Today and the Inbox |

extension NativeAgentEngine {
    @MainActor func bindWaiting() {
        Task { [waiting, countsFeed, today, pages, deviceSync] in
            if let deviceSync { await waiting.bind(deviceSync) }
            for await _ in await waiting.changes() {
                await countsFeed.updateWaiting(waiting.current().face)
                await today.waitingChanged()
                await pages.changed(page: "inbox")
            }
        }
    }
}
