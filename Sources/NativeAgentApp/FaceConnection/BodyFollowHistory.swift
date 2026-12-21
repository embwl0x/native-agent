import BodyRuntime
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `BodyFollowHistory.swift` | Attach the connected Face to presentation memory and submit journal receipts |

actor BodyFollowHistory {
    private let dataRoot: URL
    private let feed: SettingsFeedProjection
    private var storage: MemoryStorage?
    private var connection: UUID?

    init(dataRoot: URL, feed: SettingsFeedProjection) {
        self.dataRoot = dataRoot
        self.feed = feed
    }

    func load(connection: UUID) async {
        self.connection = connection
        storage = nil
        do {
            let owner = try await MemoryStore.resolvedStorage(dataRoot: dataRoot)
            guard self.connection == connection else { return }
            storage = owner
            try await owner.attachPresentation(connection: connection) { [feed] in feed.updateWindow($0) }
        } catch {
            if self.connection == connection, storage == nil {
                feed.updateWindow(.init(issue: "Presentation memories are unavailable.", connection: connection))
            }
            ModuleLog.app("Could not load presentation memories: %@", error.localizedDescription)
        }
    }

    func settle(through id: UUID) async throws {
        guard let storage else { throw MemoryV2Error.storageUnavailable }
        try await storage.settlePresentation(through: id)
    }
}
